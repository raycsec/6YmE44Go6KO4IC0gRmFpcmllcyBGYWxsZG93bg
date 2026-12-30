#if os(iOS) && targetEnvironment(simulator)
import Foundation
import UIKit
import XCTest

/// The only external action allowed is a tap on the system Cancel button.
/// An unseen, ambiguous or disabled control fails the test.
final class DocumentCancel137: XCTestCase {
    private enum Stop: Error { case wrongState }
    @MainActor private func wait(_ phase:Int, diagnosis:()->Void = {}, _ test:()->Bool) throws {
        FileHandle.standardOutput.write(Data("DX12 \(phase) 0\n".utf8))
        let end=ProcessInfo.processInfo.systemUptime+22
        var hits=0
        repeat {
            hits=test() ? hits+1 : 0
            if hits==2 {
                FileHandle.standardOutput.write(Data("DX12 \(phase) 1\n".utf8))
                return
            }
            RunLoop.current.run(until:Date().addingTimeInterval(0.14))
        } while ProcessInfo.processInfo.systemUptime<end
        diagnosis()
        XCTFail("DOC137 phase \(phase)")
        throw Stop.wrongState
    }
    @MainActor private func control(_ app:XCUIApplication,_ name:String)->XCUIElementQuery {
        app.descendants(matching:.any).matching(identifier:name)
    }
    private func pairedPrompt(_ name:String,_ phase:Int)->String? {
        switch (name,phase) {
        case ("confirm",14): return "cancel"
        case ("storage-confirm",45),("storage-confirm",46): return "storage-cancel"
        default: return nil
        }
    }
    @MainActor private func tap(_ app:XCUIApplication,_ name:String,_ phase:Int) throws {
        guard ["start","next-line","reader-menu","return-home","confirm","chapters","manage-works",
               "export-saves","import-saves","storage-confirm"].contains(name) else { throw Stop.wrongState }
        let query=control(app,name)
        var last:CGRect?
        var mask=0, matches=0, alerts=0
        func sample() -> Bool {
            let e=query.firstMatch
            matches=query.count
            alerts=app.alerts.count
            mask=matches==1 ? 1:0
            if app.state == .runningForeground { mask |= 2 }
            if alerts==0 {
                mask |= 4
            } else if alerts==1, let other=pairedPrompt(name,phase),
                      app.alerts.containing(.button,identifier:name)
                        .containing(.button,identifier:other).count==1,
                      app.buttons.matching(identifier:name).count==1,
                      app.buttons.matching(identifier:other).count==1,
                      app.alerts.count==1 {
                mask |= 4
            }
            if matches==1 && e.exists && e.identifier==name {
                mask |= 8
                if e.isEnabled { mask |= 16 }
                if e.isHittable { mask |= 32 }
                let r=e.frame
                if !r.isEmpty && (phase != 10 || (app.frame.width>app.frame.height && app.frame.contains(r))) {
                    mask |= 64
                    if phase != 10 || last==r { mask |= 128 }
                    last=r
                } else { last=nil }
            } else { last=nil }
            return mask==255
        }
        try wait(phase, diagnosis:{
            let text="DG137 \(phase) \(mask) \(min(2,matches)) \(min(2,alerts))\n"
            FileHandle.standardOutput.write(Data(text.utf8))
        }) { sample() }
        guard sample() else { throw Stop.wrongState }
        query.firstMatch.tap()
    }
    @MainActor private func launch(_ flag:String) -> XCUIApplication {
        continueAfterFailure=false
        XCUIDevice.shared.orientation = .landscapeLeft
        let app=XCUIApplication()
        app.launchArguments=["-SessionCheck",flag,"-SpeechLocalMandarin","NO",
                             "-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"]=UUID().uuidString
        app.launch()
        return app
    }
    @MainActor private func titleWithNewSlot(_ app:XCUIApplication) throws {
        for (i,key) in ["start","next-line","reader-menu","return-home","confirm"].enumerated() {
            try tap(app,key,10+i)
        }
        try wait(15) { self.control(app,"chapters").count==1 &&
            self.control(app,"chapters").firstMatch.isHittable && self.mark(app,"0.0.0.0.0") }
    }
    @MainActor private func manager(_ app:XCUIApplication) throws {
        try titleWithNewSlot(app)
        try tap(app,"chapters",16)
        try tap(app,"manage-works",17)
        try wait(18) {
            self.control(app,"import-saves").count==1 && self.control(app,"export-saves").count==1 &&
            self.control(app,"import-saves").firstMatch.isHittable &&
            self.control(app,"export-saves").firstMatch.isHittable && self.cancels(app).count==0
        }
    }
    @MainActor private func mark(_ app:XCUIApplication,_ expected:String) -> Bool {
        let query=control(app,"document-137-state")
        return query.count==1 && query.firstMatch.label==expected
    }
    @MainActor private func cancels(_ app:XCUIApplication) -> XCUIElementQuery {
        app.buttons.matching(NSPredicate(format:"label IN %@ AND identifier != %@",
                                         ["取消","Cancel"] as NSArray,"storage-cancel"))
    }
    @MainActor private func cancelSystemPanel(_ app:XCUIApplication,_ phase:Int) throws {
        let q=cancels(app)
        try wait(phase) {
            q.count==1 && q.firstMatch.isEnabled && q.firstMatch.isHittable &&
            self.control(app,"storage-cancel").count==0 &&
            self.control(app,"storage-confirm").count==0 && app.alerts.count==0
        }
        let button=q.firstMatch
        guard q.count==1, ["取消","Cancel"].contains(button.label), button.identifier != "storage-cancel",
              button.isEnabled, button.isHittable else { throw Stop.wrongState }
        button.tap()
    }
    @MainActor func testManagementExportGoesToTemporaryProfile() throws {
        let app=launch("-D137Fixed")
        defer { app.terminate() }
        try manager(app)
        let report=control(app,"files-report")
        var previous=""
        for n in 1...2 {
            try tap(app,"export-saves",20+n)
            try wait(22+n) {
                guard report.count==1 else { return false }
                let value=report.firstMatch.label
                return value.hasPrefix("已导出至游戏数据／") && value.hasSuffix(".vnsave") &&
                    value != previous && self.mark(app,"0.0.0.0.\(n)") &&
                    self.control(app,"export-saves").firstMatch.isHittable && self.cancels(app).count==0
            }
            previous=report.firstMatch.label
        }
    }
    @MainActor func testManagementImportOpensCancelsAndReopens() throws {
        let app=launch("-D137Import")
        defer { app.terminate() }
        try manager(app)
        let report=control(app,"files-report")
        try wait(30) { report.count==1 }
        let original=report.firstMatch.label
        for n in 1...2 {
            try tap(app,"import-saves",30+n)
            try cancelSystemPanel(app,32+n)
            try wait(34+n) {
                self.mark(app,"\(n).\(n).0.0.0") && self.cancels(app).count==0 &&
                self.control(app,"import-saves").firstMatch.isHittable &&
                report.count==1 && report.firstMatch.label==original && app.alerts.count==0
            }
        }
    }
    @MainActor func testSettingsSlotsOnlyCancelResetsOnReturn() throws {
        let app=launch("-D137Settings")
        defer { app.terminate() }
        try titleWithNewSlot(app)
        for n in 1...2 {
            XCUIDevice.shared.press(.home)
            try wait(40+n) { app.state == .runningBackground || app.state == .runningBackgroundSuspended }
            app.activate()
            try wait(42+n) {
                self.control(app,"storage-saves").count==1 && self.control(app,"storage-confirm").count==1 &&
                self.control(app,"storage-confirm").firstMatch.label=="选择保存位置" &&
                self.control(app,"storage-cancel").count==1 && self.cancels(app).count==0
            }
            try tap(app,"storage-confirm",44+n)
            try cancelSystemPanel(app,46+n)
            try wait(48+n) {
                self.mark(app,"0.0.\(n).\(n).0") && self.control(app,"storage-confirm").count==0 &&
                self.control(app,"storage-close").count==0 && self.cancels(app).count==0 &&
                self.control(app,"chapters").firstMatch.isHittable && app.alerts.count==0
            }
        }
    }
}
#endif
#if os(iOS) && targetEnvironment(simulator)
import Foundation
import UIKit
import XCTest

// A new XCUITest target in a disposable simulator. No score is written.
final class Speed137: XCTestCase {
    @MainActor private var serial = 0
    @MainActor private var actionSite:UInt = 0
    @MainActor private var nonce = ""
    @MainActor private var phone = false
    @MainActor private var app:XCUIApplication!
    @MainActor private func mark(_ row:Int,_ phase:String) {
        let family = phone ? "iPhone" : "iPad"
        FileHandle.standardOutput.write(Data("SP137 \(nonce) \(family) \(serial) \(row) \(phase)\n".utf8))
    }
    @MainActor private func waitFor(_ name:String,_ limit:Double = 10, site:UInt = #line,
                                    _ body:@MainActor () -> Bool) {
        let stop=ProcessInfo.processInfo.systemUptime+limit
        repeat {
            if body() { return }
            RunLoop.current.run(until:Date().addingTimeInterval(0.075))
        } while ProcessInfo.processInfo.systemUptime < stop
        FileHandle.standardOutput.write(Data("SG137 \(site) \(actionSite)\n".utf8))
        XCTFail("SP137 unmet " + name)
    }
    @MainActor private func node(_ id:String) -> XCUIElement {
        app.descendants(matching:.any).matching(identifier:id).firstMatch
    }
    @MainActor private func unique(_ id:String) -> Bool {
        app.descendants(matching:.any).matching(identifier:id).count == 1
    }
    @MainActor private func gone(_ id:String) {
        waitFor("removed " + id) { !self.node(id).exists }
    }
    @MainActor private func selected(_ id:String,_ value:Bool = true) {
        waitFor("selection " + id) { self.unique(id) && self.node(id).isSelected == value }
    }
    @MainActor private func numbers(_ s:String) -> [Int] {
        s.split(whereSeparator:{ !$0.isNumber }).compactMap { Int(String($0)) }
    }
    @MainActor private func value(_ id:String) -> String {
        let e=node(id)
        return e.exists ? (e.value as? String ?? "") : ""
    }
    @MainActor private func drag(_ e:XCUIElement,_ x:CGFloat,_ y:CGFloat,_ x1:CGFloat,_ y1:CGFloat) {
        let p=e.coordinate(withNormalizedOffset:CGVector(dx:x,dy:y))
        let q=e.coordinate(withNormalizedOffset:CGVector(dx:x1,dy:y1))
        XCTAssertTrue(app.frame.contains(p.screenPoint) && app.frame.contains(q.screenPoint))
        p.press(forDuration:0.12,thenDragTo:q,withVelocity:.slow,thenHoldForDuration:0.22)
    }
    @MainActor @discardableResult private func ready(_ id:String,_ rail:String = "",site:UInt = #line) -> XCUIElement {
        actionSite=site
        let item=node(id)
        waitFor("unique " + id,22) { self.unique(id) && item.exists && item.isEnabled && !item.frame.isEmpty }
        var container:XCUIElement?
        if rail == "preview" {
            let q=app.scrollViews.containing(.button,identifier:id)
            if q.count == 1 { container=q.firstMatch }
        } else if !rail.isEmpty {
            container=node(rail)
        }
        if let area=container,area.exists {
            for _ in 0..<12 {
                let box=area.frame.intersection(app.frame),target=item.frame
                if item.isHittable && box.contains(CGPoint(x:target.midX,y:target.midY)) {break}
                let down=target.midY > box.midY
                // Scroll only the ancestor that owns the target. Keep the release inside it.
                drag(area,0.49,down ? 0.79:0.21,0.49,down ? 0.21:0.79)
            }
        }
        waitFor("hittable " + id) {
            item.exists && item.isEnabled && item.isHittable && !item.frame.isEmpty &&
            self.app.frame.intersects(item.frame) && self.unique(id)
        }
        return item
    }
    @MainActor private func observe(_ n:Int,_ id:String,_ area:String,
                                    _ action:@MainActor (XCUIElement)->Void,
                                    _ post:@MainActor ()->Void) {
        let target=ready(id,area)
        XCTAssertEqual(target.identifier,id)
        serial+=1
        mark(n,"before")
        action(target)
        mark(n,"action")
        post()
        mark(n,"result")
    }
    @MainActor private func tap(_ n:Int,_ id:String,_ area:String = "",
                                _ post:@MainActor ()->Void) {
        observe(n,id,area,{ $0.tap() },post)
    }
    @MainActor private func tab(_ n:Int) {
        let id="settings-tab-\(n)"
        ready(id).tap()
        selected(id)
    }
    @MainActor private func title() {
        var old=CGRect.zero,stable=0
        waitFor("stable title",45) {
            let e=self.node("settings")
            guard self.app.state == .runningForeground,self.app.frame.width > self.app.frame.height,
                  self.unique("settings"),e.isEnabled,e.isHittable,self.node("start").isHittable,
                  !e.frame.isEmpty,self.app.frame.contains(e.frame) else {stable=0;return false}
            stable=(old==e.frame) ? stable+1:1
            old=e.frame
            return stable>=3
        }
    }
    @MainActor private func preview() {
        selected("settings-language-both")
        selected("settings-language-zh",false)
        selected("settings-language-ja",false)
        waitFor("paired neutral preview") {
            let p=self.node("settings-preview-primary"),q=self.node("settings-preview-secondary")
            return self.unique("settings-preview-primary") && self.unique("settings-preview-secondary") &&
                p.label=="清晨到站。" && q.label=="早朝、駅に着いた。"
        }
    }
    @MainActor private func subtitles(first:Bool) {
        title()
        ready("settings").tap()
        selected("settings-tab-0")
        tab(1)
        if first {
            ready("settings-language-both","subtitle-controls").tap()
        }
        preview()
    }
    @MainActor private func titleReturn() {
        ready("panel-done").tap()
        gone("settings-tab-0")
        title()
    }

    // The first three integers give the visible range. In bilingual mode
    // the same range occurs twice, once in each accessible description.
    @MainActor private func fontRange() -> [Int] {
        let v=numbers(value("font-thumb"))
        guard v.count >= 3,v[0]>0,v[0]<=v[1],v[1]<=v[2] else {return []}
        guard v.count==3 || (v.count==6 && Array(v[3...])==Array(v[0...2])) else {return []}
        return Array(v.prefix(3))
    }
    @MainActor private func fontPanel(selectedFont:Bool) {
        selected("settings-tab-1")
        tap(410,"font-installed","subtitle-controls") {
            self.ready("font-refresh")
            self.ready("font-back")
            self.ready("font-list")
            self.ready("font-thumb")
            self.waitFor("nonempty installed rows") {
                let p=self.fontRange()
                return p.count==3 && p[2]>1 && self.node("font-default").exists &&
                    self.node("font-default").isEnabled==selectedFont
            }
        }
    }
    @MainActor private func refresh(_ name:String) {
        let old=numbers(value("font-refresh"))
        XCTAssertEqual(old.count,2)
        guard let revision=old.first else {XCTFail("missing revision");return}
        let before=fontRange()
        tap(313,"font-refresh") {
            self.waitFor("refreshed catalog",22) {
                let p=self.fontRange()
                return p.count==3 && before.last==p.last &&
                    self.numbers(self.value("font-refresh"))==[revision+1,1] &&
                    self.node("font-refresh").isEnabled && !self.node("font-loading").exists
            }
            self.selected(name)
            XCTAssertTrue(self.node("font-default").isEnabled)
        }
    }
    @MainActor private func backFromFont() {
        tap(314,"font-back") {
            self.gone("font-back")
            self.gone("font-list")
            self.ready("font-installed","subtitle-controls")
            self.selected("settings-tab-1")
            self.preview()
        }
    }
    @MainActor private func fonts() {
        fontPanel(selectedFont:false)
        let start=fontRange()
        guard start.count==3,start[0]==1,start[1]<start[2] else {XCTFail("need a multi-page font catalog");return}
        let end=start[2], finalFirst=start[2]-start[1]+1
        // Every actual swipe gets independent phases. Exhaustion must show the last row.
        for _ in 0..<min(end,64) {
            let from=fontRange()
            guard from.count==3 else {XCTFail("invalid range");return}
            if from==[finalFirst,end,end] {break}
            observe(411,"font-list","",{ self.drag($0,0.5,0.84,0.5,0.16) }) {
                self.waitFor("font list moved") {
                    let p=self.fontRange()
                    return p.count==3 && p[2]==end && p[0]>=from[0] && p[1]>=from[1] && p != from
                }
            }
        }
        XCTAssertEqual(fontRange(),[finalFirst,end,end])
        // First return to the top. Then use the thumb itself for a full downward and reverse pass.
        for bottom in [false,true,false] {
            let r=ready("font-thumb").frame
            XCTAssertGreaterThan(r.height,44)
            let inset=min(0.45,22/r.height)
            let from=bottom ? inset:1-inset
            let to:CGFloat=bottom ? 0.998:0.002
            observe(412,"font-thumb","",{ self.drag($0,0.5,from,0.5,to) }) {
                self.waitFor("font thumb endpoint") {
                    let p=self.fontRange()
                    return p.count==3 && p[2]==end && (bottom ? p==[finalFirst,end,end] : p==start)
                }
            }
        }
        let list=ready("font-list")
        let options=app.buttons.matching(NSPredicate(format:"identifier BEGINSWITH %@", "local-font-"))
        guard let font=options.allElementsBoundByIndex.filter({ $0.isHittable && list.frame.contains($0.frame) })
            .min(by: { $0.frame.minY < $1.frame.minY }) else {XCTFail("no visible installed face");return}
        let chosen=font.identifier
        XCTAssertFalse(font.isSelected)
        font.tap()
        gone("font-back")
        selected("settings-tab-1")
        preview()
        fontPanel(selectedFont:true)
        selected(chosen)
        refresh(chosen)
        refresh(chosen)
        backFromFont()
        fontPanel(selectedFont:true)
        selected(chosen)
        tap(312,"font-default") {
            self.gone("font-back")
            self.selected("settings-tab-1")
            self.preview()
            self.waitFor("builtin selection") {
                ["song","hei","rounded"].filter {self.node("font-"+$0).isSelected}.count==1
            }
        }
        fontPanel(selectedFont:false)
        backFromFont()
    }

    @MainActor private func reading(_ id:String) -> Int? {
        let spoken=numbers(value(id))
        let label=node(id+"-value")
        guard let v=spoken.first,spoken.allSatisfy({ $0==v }),(0...100).contains(v),label.exists else {return nil}
        let text=label.label
        if id=="text-interval" {
            if v==0 { return text.contains("立即") ? 0:nil }
            return text=="\(v) ms" ? v:nil
        }
        return text=="\(v)%" ? v:nil
    }
    @MainActor private func gauge(_ id:String,_ target:Int) {
        let slider=ready(id,"subtitle-controls")
        XCTAssertEqual(slider.elementType,.slider)
        let frame=slider.frame
        guard let prior=reading(id),frame.width>=44 else {XCTFail("invalid initial value "+id);return}
        let position=id=="text-interval" ? 100-prior : prior
        let edge=min(CGFloat(16),frame.width/4)/frame.width
        let begin=edge+(1-2*edge)*CGFloat(position)/100
        let stop:CGFloat=target==0 ? 0.002 : target==100 ? 0.998 : edge+(1-2*edge)*CGFloat(target)/100
        XCTAssertTrue(abs(begin-stop)*frame.width>5)
        XCTAssertTrue(node("subtitle-controls").frame.insetBy(dx:-1,dy:-1).contains(frame))
        drag(slider,begin,0.5,stop,0.5)
    }
    @MainActor private func opacity(_ n:Int,_ id:String) -> Int {
        ready(id,"subtitle-controls")
        guard let initial=reading(id) else {XCTFail("missing gauge "+id);return -1}
        // An initial midpoint is displaced before the measured pass.
        var path=abs(initial-50)<20 ? [90] : []
        path += [50,0,100,38]
        var accepted=initial
        for goal in path {
            let previous=accepted
            observe(n,id,"subtitle-controls",{ _ in self.gauge(id,goal) }) {
                self.waitFor("gauge "+id) {
                    guard let v=self.reading(id),v != previous else {return false}
                    let tolerance=goal==100 || goal==0 ? 0 : 9
                    guard abs(v-goal)<=tolerance else {return false}
                    accepted=v
                    return true
                }
                self.preview()
            }
        }
        return accepted
    }
    @MainActor private func endpoint(_ n:Int,_ id:String,_ ms:Int) {
        let slider="text-interval"
        ready(slider,"subtitle-controls")
        XCTAssertNotEqual(reading(slider),ms)
        tap(n,id,"subtitle-controls") {
            self.waitFor("millisecond endpoint") { self.reading(slider)==ms }
            self.gauge(slider,50)
            self.waitFor("leave endpoint") {
                guard let v=self.reading(slider) else { return false }
                return (38...62).contains(v)
            }
            self.preview()
        }
    }
    @MainActor private func controls() -> [String:Int] {
        var saved=[String:Int]()
        let overlay=ready("layout-overlay","subtitle-controls")
        if !overlay.isSelected { overlay.tap() }
        selected("layout-overlay")
        if phone {
            saved["plate-opacity"]=opacity(428,"plate-opacity")
            saved["border-opacity"]=opacity(429,"border-opacity")
            saved["button-opacity"]=opacity(430,"button-opacity")
        }
        endpoint(433,"text-interval-max",100)
        endpoint(432,"text-interval-min",0)
        saved["text-interval"]=reading("text-interval")
        XCTAssertNotNil(saved["text-interval"])
        return saved
    }
    @MainActor private func reload(_ saved:[String:Int]) {
        XCUIDevice.shared.press(.home)
        waitFor("background flush",25) {
            self.app.state == .runningBackground || self.app.state == .runningBackgroundSuspended
        }
        app.terminate()
        XCTAssertTrue(app.wait(for:.notRunning,timeout:15))
        app.launch()
        subtitles(first:false)
        selected("layout-overlay")
        for id in ["plate-opacity","border-opacity","button-opacity","text-interval"] {
            if let expected=saved[id] {
                ready(id,"subtitle-controls")
                waitFor("reloaded "+id) { self.reading(id)==expected }
            }
        }
        fontPanel(selectedFont:false)
        backFromFont()
        titleReturn()
    }
    @MainActor private func numberedFrame(_ n:Int) -> Bool {
        let e=node("settings-speed-frame")
        guard e.exists else {return false}
        let v=numbers(e.label)
        return v.first==n && v.allSatisfy { $0==n }
    }
    @MainActor private func samples() {
        tab(4)
        let motion=ready("setting-option-reducedMotion","visual-controls")
        if !motion.isSelected { motion.tap() }
        selected("setting-option-reducedMotion")
        // New visit starts at 1 even if the old animation advanced during scrolling.
        tab(1)
        tab(4)
        waitFor("first frame") { self.numberedFrame(1) }
        tap(309,"settings-speed-frame","preview") {
            self.ready("settings-speed-close")
            let next=self.ready("settings-speed-next")
            XCTAssertFalse(self.node("settings-speed-prev").isEnabled)
            next.tap()
            self.ready("settings-speed-prev")
            self.ready("settings-speed-close").tap()
            self.gone("settings-speed-close")
            self.selected("settings-tab-4")
            self.waitFor("second frame returned") { self.numberedFrame(2) }
        }
        ready("setting-option-reducedMotion","visual-controls").tap()
        selected("setting-option-reducedMotion",false)
        let play=ready("settings-speed-replay","preview")
        XCTAssertTrue(play.label.contains("重播预览"))
        XCTAssertTrue(numberedFrame(2))
        tap(308,"settings-speed-replay","preview") {
            self.waitFor("restart at frame one",3) { self.numberedFrame(1) }
            self.waitFor("replay progressed",12) { (2...5).contains { self.numberedFrame($0) } }
            self.selected("settings-tab-4")
            self.gone("settings-speed-close")
        }
    }

    @MainActor private func stillInside() {
        selected("settings-tab-4")
        gone("settings-insert-close")
        gone("settings-insert-sheet")
    }
    @MainActor private func retry(_ leave:Bool) {
        let button=ready("picture-retry","preview")
        XCTAssertEqual(numbers(button.value as? String ?? ""),[1,0])
        gone("settings-insert-open")
        stillInside()
        tap(541,"picture-retry","preview") {
            self.gone("picture-retry")
            if leave {
                self.waitFor("decode suspended") { self.value("settings-tab-4")=="SP137-held" }
                self.tab(1)
                self.preview()
                self.waitFor("deferred delivery was discarded",12) {
                    self.value("settings-tab-1")=="SP137-released"
                }
                self.gone("settings-insert-open")
                self.gone("settings-insert-close")
                self.gone("picture-retry")
                self.selected("settings-tab-1")
            } else {
                let opened=self.ready("settings-insert-open","preview")
                XCTAssertEqual(self.numbers(opened.value as? String ?? ""),[2,1])
                self.stillInside()
            }
        }
    }
    @MainActor private func inserts() {
        ready("start").tap()
        let reading=ready("next-line").label
        XCTAssertFalse(reading.isEmpty)
        ready("reader-menu").tap()
        ready("menu-tab-1").tap()
        selected("menu-tab-1")
        ready("game-settings","menu-actions").tap()
        selected("settings-tab-0")
        tab(4)
        retry(true)
        tab(4)
        retry(false)
        for _ in 0..<2 {
            tap(311,"settings-insert-replay","preview") {
                self.waitFor("replay is running") {
                    let replay=self.node("settings-insert-replay")
                    return replay.exists && !replay.isEnabled
                }
                self.stillInside()
                self.ready("settings-insert-replay","preview")
                self.ready("settings-insert-open","preview")
            }
            tap(310,"settings-insert-open","preview") {
                self.ready("settings-insert-close")
                self.waitFor("full-size insert") {
                    self.unique("settings-insert-sheet") && self.unique("settings-insert-label")
                    && !self.node("settings-insert-label").label.isEmpty
                }
                self.ready("settings-insert-close").tap()
                self.stillInside()
                self.ready("settings-insert-open","preview")
            }
        }
        ready("panel-done").tap()
        selected("menu-tab-1")
        ready("panel-done","menu-actions").tap()
        gone("menu-tab-1")
        XCTAssertEqual(ready("next-line").label,reading)
    }
    @MainActor func testFontCatalogAndDefault12() { exercise(1) }
    @MainActor func testGaugesPreviewReload12() { exercise(2) }
    @MainActor func testInsertRetryAndReturn12() { exercise(3) }
    @MainActor private func exercise(_ mode:Int) {
        serial=0
        actionSite=0
        continueAfterFailure=false
        app=XCUIApplication()
        let hardware=XCUIDevice.shared
        let prior=hardware.orientation
        let family=UIDevice.current.userInterfaceIdiom
        XCTAssertTrue(family == .phone || family == .pad)
        phone = family == .phone
        nonce=UUID().uuidString
        app.launchArguments=["-ClassicDemo","-InsertNavigation","-Speed137","-AppleLanguages","(zh-Hans)",
                             "-AppleLocale","zh_CN","-SpeechLocalMandarin","NO"]
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"]=nonce
        hardware.orientation=phone ? .landscapeLeft:.landscapeRight
        defer {
            if app.state != .notRunning { app.terminate() }
            if prior.isLandscape || prior.isPortrait { hardware.orientation=prior }
        }
        mark(0,"begin")
        app.launch()
        subtitles(first:true)
        switch mode {
        case 1:
            fonts()
            titleReturn()
        case 2:
            let saved=controls()
            samples()
            titleReturn()
            reload(saved)
            mark(0,"reloaded")
        case 3:
            titleReturn()
            inserts()
        default: XCTFail("unknown segment")
        }
        mark(0,"end")
    }
}
#endif
