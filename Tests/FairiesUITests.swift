#if os(iOS) && targetEnvironment(simulator)
import Foundation
import UIKit
import XCTest

@MainActor private enum WindowGate {
    struct Sample {
        let window: XCUIElement
        let frame: CGRect
    }
    static func sample(_ app:XCUIApplication, _ id:String="", allowKeyboard:Bool=false,
                       landscape:Bool=true) -> Sample? {
        guard app.state == .runningForeground,
              allowKeyboard || app.keyboards.count==0 else { return nil }
        // .isModal containers can appear as alerts even when the target is
        // their own child. A count alone cannot identify an interruption.
        let alerts=app.alerts.count
        if alerts>0 {
            guard !id.isEmpty,app.alerts.containing(.any,identifier:id).count==alerts,
                  app.alerts.count==alerts else { return nil }
        }
        let windows=id.isEmpty ? app.windows : app.windows.containing(.any,identifier:id)
        guard windows.count==1 else { return nil }
        let window=windows.firstMatch
        guard window.exists else { return nil }
        let frame=window.frame
        guard frame.width>=44, frame.height>=44, !landscape || frame.width>=frame.height,
              [frame.minX,frame.minY,frame.width,frame.height].allSatisfy({$0.isFinite}) else { return nil }
        return Sample(window:window,frame:frame)
    }
    static func owner(_ app:XCUIApplication, _ id:String="", allowKeyboard:Bool=false,
                      landscape:Bool=true) -> XCUIElement? {
        sample(app,id,allowKeyboard:allowKeyboard,landscape:landscape)?.window
    }

    // Rotation changes only the reported screenPoint. The normalized input is unchanged.
    enum Axes:CaseIterable {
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
    static func axes(_ window:XCUIElement,_ screen:CGRect) -> Axes? {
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

    static func drag(_ start:CGPoint,_ end:CGPoint,axes:Axes,screen:CGRect,area:CGRect,
                     path:(x:CGFloat,start:CGFloat,end:CGFloat)) -> Bool {
        let p=axes.local(start,in:screen),q=axes.local(end,in:screen)
        let x=screen.minX+screen.width*path.x
        let a=CGPoint(x:x,y:screen.minY+screen.height*path.start)
        let b=CGPoint(x:x,y:screen.minY+screen.height*path.end)
        return screen.contains(p) && screen.contains(q) && fits(p,a,area) && fits(q,b,area) &&
            abs(p.x-q.x)<=2 && abs(p.y-q.y)>10 && (p.y<q.y)==(path.start<path.end)
    }

    static func restore(_ app:XCUIApplication,_ id:String,prior:inout CGRect?) -> Bool {
        guard let sample=sample(app,id) else {prior=nil;return false}
        let screen=sample.frame, w=sample.window
        guard prior==screen else {prior=screen;return false}
        let touch=w.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.5))
        guard let axes=axes(w,screen) else {prior=nil;return false}
        let fixed=touch.screenPoint
        let center=CGPoint(x:screen.midX,y:screen.midY)
        guard fits(axes.local(fixed,in:screen),center,screen),
              Self.sample(app,id)?.frame==screen,w.exists,w.frame==screen,
              touch.screenPoint==fixed else {prior=nil;return false}
        touch.tap()
        return true
    }

    static func elementTap(_ app:XCUIApplication,_ id:String,_ element:XCUIElement,_ x:CGFloat,_ y:CGFloat) -> Bool {
        guard let sample=sample(app,id),element.exists else { return false }
        let screen=sample.frame, w=sample.window, box=element.frame
        let view=box.intersection(screen)
        let target=CGPoint(x:box.minX+box.width*x,y:box.minY+box.height*y)
        guard !view.isEmpty,view.contains(target),let mapping=axes(w,screen) else { return false }
        let touch=element.coordinate(withNormalizedOffset:CGVector(dx:x,dy:y))
        let point=touch.screenPoint
        guard fits(mapping.local(point,in:screen),target,view),element.exists,element.frame==box,
              Self.sample(app,id)?.frame==screen,w.frame==screen,touch.screenPoint==point else { return false }
        touch.tap()
        return true
    }
}

final class FairiesUITests: XCTestCase {
    override func setUp() {
        super.setUp()
        addTeardownBlock {
            await MainActor.run {
                let app=XCUIApplication()
                if app.state != .notRunning {app.terminate()}
                XCTAssertTrue(app.wait(for:.notRunning,timeout:10))
            }
        }
    }
    @MainActor private func fixture(_ flag: String?, extra: [String] = [], run: @MainActor (XCUIApplication) -> Void) {
        continueAfterFailure = false
        let launch = XCUIApplication()
        let device = XCUIDevice.shared
        let previous = device.orientation
        defer {
            if launch.state != .notRunning { launch.terminate() }
            XCTAssertTrue(launch.wait(for:.notRunning,timeout:12))
            if previous != device.orientation && (previous.isPortrait || previous.isLandscape) {
                device.orientation = previous
            }
        }
        launch.launchArguments = ["-SessionCheck"] + (flag.map { [$0] } ?? []) +
                              ["-AppleLanguages", "(zh-Hans)",
                               "-AppleLocale", "zh_CN", "-SpeechLocalMandarin", "NO"] + extra
        launch.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"] = UUID().uuidString
        if extra.contains("-RV900") { launch.launchEnvironment["PORTRAIT_ROUTE"]="index" }
        if extra.contains("-RV899") || extra.contains("-RV901") {
            launch.launchEnvironment["PORTRAIT_ROUTE"]="guided"
        }
        if device.orientation != .landscapeLeft {
            device.orientation = .landscapeLeft
            eventually("initial landscape") { device.orientation == .landscapeLeft }
        }
        launch.launch()
        XCTAssertTrue(launch.wait(for:.runningForeground,timeout:25))
        // A preceding method might have rotated then terminated its scene.
        // Get a fresh AX proxy after foreground entry and wait for the real
        // title before inspecting windows. Never launch a second time.
        let app=XCUIApplication()
        XCTAssertTrue(app.wait(for:.runningForeground,timeout:15))
        XCTAssertTrue(app.buttons.matching(identifier:"start").firstMatch.waitForExistence(timeout:32))
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout:16))
        // The startup surface and the selected title can expose different
        // elements at the same identifier. Wait for two real landscape frames.
        var previousTitle:CGRect?
        eventually("stable title",seconds:40,failure:{self.detail("start",app,#line)}) {
            let window=app.windows.firstMatch
            let buttons=app.buttons.matching(identifier:"start")
            guard app.state == .runningForeground,window.exists,window.frame.width>=window.frame.height,
                  buttons.count==1 else { previousTitle=nil; return false }
            let start=buttons.firstMatch
            guard start.exists,start.isEnabled,start.isHittable,!start.frame.isEmpty
            else { previousTitle=nil; return false }
            let frame=start.frame
            defer { previousTitle=frame }
            return previousTitle == frame
        }
        run(app)
    }

    @MainActor private func node(_ id: String, _ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    // Failures carry only known identifiers, state and geometry. No labels,
    // typed values, accessibility dumps, screenshots or device paths.
    @MainActor private func detail(_ id:String,_ app:XCUIApplication,_ line:UInt) -> String {
        let matches=app.descendants(matching:.any).matching(identifier:id)
        let count=matches.count
        var result="line \(line) \(id) n=\(count) b=\(app.buttons.matching(identifier:id).count)"
        for index in 0..<min(2,count) {
            let element=matches.element(boundBy:index)
            guard element.exists else { continue }
            let rect=element.frame
            let shape=[rect.minX,rect.minY,rect.width,rect.height].map { value in
                value.isFinite && abs(value) < 50000 ? String(Int(value.rounded())):"?"
            }.joined(separator:",")
            result += " t\(element.elementType.rawValue)[\(shape)]"
            result += element.isEnabled ? "e":"-"
            result += element.isHittable ? "h":"-"
            result += element.isSelected ? "s":"-"
        }
        let active=["reader-menu","menu-actions","start","panel-done","sheet-back",
                    "title-picture","test-column","gallery-jump-field","guide-close"]
        let landmarks=active.enumerated().compactMap { offset,key in
            self.node(key,app).exists ? String(offset):nil
        }.joined()
        return result+" w\(app.windows.count) k\(app.keyboards.count) a\(app.alerts.count) ui"+landmarks
    }

    @MainActor private func eventually(_ what: String, seconds: TimeInterval = 18,
                                       observations:Int=1,
                                       failure:(@MainActor () -> String)?=nil,
                                       _ check: @MainActor () -> Bool) {
        let began=ProcessInfo.processInfo.systemUptime
        var attempts=0
        repeat {
            attempts += 1
            if check() { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.08))
        } while attempts < observations || ProcessInfo.processInfo.systemUptime < began+seconds
        let elapsed=Int(ProcessInfo.processInfo.systemUptime-began)
        XCTFail("Missing transition: " + what + " [\(attempts) checks in \(elapsed)s] " + (failure?() ?? ""))
    }

    // UIBarButtonItem may expose its non-button host and the one UIButton
    // under the same identifier on iOS 26. Accept only this exact shape.
    // Any other duplicate, especially a second active button, is a failure.
    @MainActor private func uniqueTarget(_ id:String,_ app:XCUIApplication,
                                         item:XCUIElement,line:UInt)->XCUIElement {
        let matches=app.descendants(matching:.any).matching(identifier:id)
        let count=matches.count
        if count==1 { return item }
        if count==2, id=="sheet-back" || id=="panel-done" {
            let buttons=app.buttons.matching(identifier:id)
            let wrappers=app.otherElements.matching(identifier:id)
            let toolbar=app.navigationBars.buttons.matching(identifier:id)
            if buttons.count==1,wrappers.count==1,toolbar.count==1,
               !buttons.firstMatch.frame.isEmpty,buttons.firstMatch.frame==wrappers.firstMatch.frame,
               buttons.firstMatch.frame==toolbar.firstMatch.frame {
                return buttons.firstMatch
            }
        }
        XCTFail("Nonunique control "+detail(id,app,line))
        return item
    }

    @MainActor @discardableResult
    private func reachable(_ id: String, _ app: XCUIApplication,
                           enabled: Bool = true,line:UInt = #line) -> XCUIElement {
        let title=id=="settings" || id=="start"
        var element = node(id, app)
        var previous:CGRect?
        let toolbarControl=id=="sheet-back" || id=="panel-done"
        eventually(id,seconds:title ? 28:18,observations:2,failure:{self.detail(id,app,line)}) {
            element=self.node(id,app)
            if toolbarControl { element=app.buttons.matching(identifier:id).firstMatch }
            guard element.exists,element.isEnabled==enabled,element.isHittable || !enabled
            else { previous=nil; return false }
            guard title else { return true }
            let buttons=app.buttons.matching(identifier:id)
            guard app.state == .runningForeground,buttons.count==1 else { previous=nil; return false }
            let button=buttons.firstMatch
            guard button.exists,button.isEnabled==enabled,button.isHittable || !enabled
            else { previous=nil; return false }
            let frame=button.frame
            defer { previous=frame; element=button }
            return !frame.isEmpty && previous==frame
        }
        element=uniqueTarget(id,app,item:element,line:line)
        XCTAssertFalse(element.frame.isEmpty)
        return element
    }

    @MainActor private func tap(_ id: String, _ app: XCUIApplication,line:UInt = #line) {
        reachable(id, app,line:line).tap()
        if id.hasPrefix("menu-tab-") {
            eventually("selected "+id,failure:{self.detail(id,app,line)}) {
                let active=self.node(id,app)
                return active.exists && active.isSelected && self.node("menu-actions",app).exists
            }
        }
    }

    @MainActor private func absent(_ id: String, _ app: XCUIApplication,line:UInt = #line) {
        var misses = 0
        eventually("dismiss " + id,seconds:25,observations:4,failure:{self.detail(id,app,line)}) {
            misses = self.node(id, app).exists ? 0 : misses + 1
            return misses >= 3
        }
    }

    @MainActor private func revealInMenu(_ id: String, _ app: XCUIApplication,
                                          in area: String = "menu-actions",line:UInt = #line) {
        XCTAssertTrue(node(area,app).waitForExistence(timeout:8),detail(area,app,line))
        for _ in 0..<7 {
            // Selecting a group replaces the ScrollView and invalidates the
            // old accessibility snapshot. Query the real scroll host anew.
            let scroll=app.scrollViews.matching(identifier:area).firstMatch
            let region=scroll.exists ? scroll:node(area,app)
            let button=node(id,app)
            guard region.exists else { break }
            let bounds=region.frame.intersection(app.windows.firstMatch.frame)
            if button.exists && button.isEnabled && button.isHittable &&
                bounds.insetBy(dx:-1,dy:-1).contains(button.frame) {
                tap(id,app,line:line)
                return
            }
            if button.exists,bounds.insetBy(dx:-1,dy:-1).contains(button.frame) {
                // Sending a swipe through a stationary and visible control
                // would target the covering element. Require a real hit.
                tap(id,app,line:line)
                return
            } else if button.exists && button.frame.minY < bounds.minY {
                region.swipeDown()
            } else { region.swipeUp() }
        }
        XCTFail("Menu: " + detail(id,app,line) + " " + detail(area,app,line))
    }

    @MainActor private func menuEntry(_ id:String,_ fallback:String,in app:XCUIApplication) {
        let identified=node(id,app)
        // Some system menu presentations retain only the localized title.
        // Never match the identically titled slot in the obscured file grid.
        let named=app.buttons.matching(NSPredicate(format:"label == %@",fallback)).firstMatch
        var selected:XCUIElement?
        eventually("native submenu "+id) {
            selected=[identified,named].first { $0.exists && $0.isHittable && $0.isEnabled }
            return selected != nil
        }
        selected?.tap()
    }

    @MainActor private func visibleCaption(_ id:String,_ app:XCUIApplication)->String {
        let label=node(id,app)
        // Text is descriptive, so it need not have an activation point.
        // Real controls are still subject to the stronger reachable() check.
        eventually("visible caption "+id) {
            label.exists && !label.label.isEmpty && !label.frame.isEmpty &&
            app.windows.firstMatch.frame.insetBy(dx:-1,dy:-1).contains(label.frame)
        }
        XCTAssertEqual(app.descendants(matching:.any).matching(identifier:id).count,1,id)
        return label.label
    }

    @MainActor private func openInsert(_ app:XCUIApplication,id:String="settings-insert-open") {
        let button=node(id,app)
        XCTAssertTrue(button.waitForExistence(timeout:6))
        // The phone's right-hand preview column can be shorter than its
        // paragraph plus the artwork. Never scroll the adjacent settings list.
        let column=app.scrollViews.containing(.button,identifier:id).firstMatch
        for _ in 0..<3 {
            if button.isHittable { break }
            XCTAssertTrue(column.exists)
            if button.frame.midY < column.frame.midY { column.swipeDown() }
            else { column.swipeUp() }
        }
        tap(id,app)
    }


    // A marker is emitted only after the corresponding XCTest assertions.
    @MainActor private func run137(_ suite:Int,_ row:Int,caller:UInt) {
        continueAfterFailure=false
        let nonce=UInt64.random(in:1...UInt64.max)
        let id="picture-pending-restore"
        let item:(save:String,hide:String,close:String,surface:String,parent:String)
        switch row {
        case 898:item=("gallery-export","gallery-hide-text","gallery-close","gallery-viewer","gallery-item-0")
        case 899:item=("portrait-export","portrait-hide","portrait-close","portrait-stage","show-cast")
        case 900:item=("portrait-export","portrait-hide","portrait-preview-close","portrait-stage","portrait-close")
        case 901:item=("portrait-result-export","portrait-result-hide","portrait-result-close","portrait-result","setup-confirm")
        case 903:item=("settings-insert-export","settings-insert-hide","settings-insert-close","settings-insert-sheet","settings-tab-4")
        default:XCTFail("unregistered media host");return
        }
        for pass in 1...2 {
            let flag=row==898 ? "-GalleryNavigation" : (row==903 ? "-InsertNavigation" : "-ClassicDemo")
            var extra=["-RV\(row)"]
            if (899...901).contains(row) { extra.append("-R8Views") }
            if pass==2 { extra.append("-RVCompact") }
            fixture(flag,extra:extra) { app in
                func note(_ p:String,_ q:String) {
                    FileHandle.standardOutput.write(Data("RV137 \(nonce) \(suite) \(row) \(pass==1 ? p:q) \(caller) 0\n".utf8))
                }
                let prefix="RV137-\(row)-\(pass)-"
                @MainActor func observed(_ key:String,_ value:String,_ enabled:Bool) -> XCUIElement {
                    eventually("pending delivery \(key)",seconds:24,failure:{ self.detail(key,app,caller) }) {
                        let element=self.node(key,app)
                        return element.exists && element.isEnabled==enabled &&
                               element.value as? String == prefix+value
                    }
                    let element=reachable(key,app,enabled:enabled,line:caller)
                    XCTAssertEqual(element.value as? String,prefix+value,line:caller)
                    return element
                }
                @MainActor func held(_ value:String) {
                    _=observed(item.save,value,false)
                    reachable(item.close,app)
                    reachable(item.hide,app)
                    absent(item.surface,app)
                    absent("picture-retry",app)
                    absent(id,app)
                    if row==898 {
                        XCTAssertEqual(reachable("gallery-index",app).label,"2 / 2")
                        reachable("gallery-inspect",app,enabled:false)
                    }
                }
                // Establish ownership through the shipping path. A thumbnail, a
                // covered portrait or an already delivered page cannot satisfy it.
                if row==898 {
                    tap("start",app)
                    tap("reader-menu",app)
                    revealInMenu("return-home",app)
                    tap("confirm",app)
                    tap("chapters",app)
                    tap("album",app)
                    reachable(item.parent,app)
                    absent(id,app)
                    tap(item.parent,app)
                    reachable(item.save,app)
                    XCTAssertEqual(reachable("gallery-index",app).label,"1 / 2")
                    absent(id,app)
                    tap("gallery-next",app)
                } else if row==903 {
                    tap("start",app)
                    tap("reader-menu",app)
                    tap("menu-tab-1",app)
                    revealInMenu("game-settings",app)
                    tap(item.parent,app)
                    absent(id,app)
                    openInsert(app)
                } else {
                    tap("chapters",app)
                    tap("show-cast",app)
                    if row==900 {
                        reachable(item.parent,app)
                        absent(id,app)
                        tap("portrait-home-0",app)
                        tap("portrait-pose-0",app)
                        tap("portrait-expression-0",app)
                    } else if row==901 {
                        reachable("portrait-stage",app)
                        tap("portrait-setup",app)
                        tap("standing_next_0",app)
                        tap("standing_next_1",app)
                        tap("setup-background",app)
                        let option=app.buttons.matching(NSPredicate(format:"label == %@", "Neutral BG"))
                        XCTAssertTrue(option.firstMatch.waitForExistence(timeout:18))
                        XCTAssertEqual(option.count,1)
                        XCTAssertTrue(option.firstMatch.isHittable)
                        option.firstMatch.tap()
                        tap("standing_next_2",app)
                        reachable(item.parent,app)
                        absent(id,app)
                        tap(item.parent,app)
                    }
                }
                held("0-0")
                tap(item.hide,app)
                absent(item.save,app)
                absent(item.close,app)
                absent(item.hide,app)
                absent(item.surface,app)
                let restore=observed(id,"0-0",true)
                XCTAssertGreaterThanOrEqual(restore.frame.width,44)
                XCTAssertGreaterThanOrEqual(restore.frame.height,44)
                XCTAssertEqual(app.buttons.matching(identifier:id).count,1)
                note("before","reentry")
                // No element.tap fallback or margin substitute.
                XCTAssertTrue(WindowGate.elementTap(app,id,restore,0.5,0.5))
                note("action","repeat")
                held("1-0")
                note("result","restored")
                tap(item.close,app)
                absent(item.close,app)
                absent(item.save,app)
                absent(id,app)
                let parent=observed(item.parent,"1-1",true)
                if row==903 {
                    XCTAssertTrue(parent.isSelected)
                    XCTAssertTrue(node("settings-insert-open",app).waitForExistence(timeout:12))
                } else if row==900 {
                    reachable("portrait-home-0",app)
                } else if row==901 {
                    reachable("setup-close",app)
                }
                note("back","returned")
            }
        }
    }

    @MainActor func testReviveGallery() {
        run137(1, 898, caller:#line)
    }
    @MainActor func testReviveStage() {
        run137(2, 899, caller:#line)
    }
    @MainActor func testReviveIndex() {
        run137(3, 900, caller:#line)
    }
    @MainActor func testReviveGuided() {
        run137(4, 901, caller:#line)
    }
    @MainActor func testReviveInsert() {
        run137(5, 903, caller:#line)
    }
}
#endif
