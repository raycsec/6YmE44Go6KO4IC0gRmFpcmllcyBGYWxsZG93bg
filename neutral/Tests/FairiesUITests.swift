import XCTest
import UIKit

// A stable window, a nonblank rendered frame and an actionable control are
// three separate observations. Never count an AX node alone as drawn content.
private struct ReaderViewport {
    private(set) var last:CGRect?
    private(set) var count=0

    mutating func observe(_ frame:CGRect) -> Bool {
        count += 1
        guard frame.minX.isFinite, frame.minY.isFinite, frame.width.isFinite,
              frame.height.isFinite, frame.width>0, frame.height>0 else {
            last=nil
            return false
        }
        defer { last=frame }
        return last == frame
    }

    // XCTest reports rotated axes on some tablets. Match both dimensions
    // and a single backing scale independently of those axes.
    static func fits(_ window:CGRect,width:Int,height:Int) -> Bool {
        guard window.width>0, window.height>0, width>0, height>0 else { return false }
        let short=min(window.width,window.height), long=max(window.width,window.height)
        let scale=(CGFloat(min(width,height))/short).rounded()
        return scale>=1 && abs(short*scale-CGFloat(min(width,height)))<=2 &&
               abs(long*scale-CGFloat(max(width,height)))<=2
    }

    static func interiorSpread(_ samples:[UInt8]) -> Int {
        guard samples.count==96*48 else { return 0 }
        var low=255,high=0
        // Ignore the status bar, home indicator and rounded screen corners.
        for row in 4..<44 {
            for column in 5..<91 {
                let value=Int(samples[96*row+column])
                low=min(low,value)
                high=max(high,value)
            }
        }
        return high-low
    }
}

@MainActor
private enum ReaderLaunch {
    // Emit only a fixed operation, a public selector and bounded numbers.
    // Geometry is in thousandths of a point. Native tap() owns hit selection.
    static func probe(_ scenario:String,_ event:String,_ id:String,
                      _ status:Int=0,_ count:Int=0,_ elapsed:Double=0,_ frame:CGRect = .zero) {
        guard ["process","home","start","settings","resume-auto","restart-new","panel-done","next-line"].contains(id) else { return }
        let shape=[frame.minX,frame.minY,frame.width,frame.height].map { v in
            v.isFinite && abs(v)<50000 ? String(Int((v*1000).rounded())):"x"
        }.joined(separator:",")
        let time=elapsed.isFinite && elapsed>=0 && elapsed<86400 ? Int((elapsed*1000).rounded()):0
        print("READER_PROBE_V1 \(scenario) \(event) \(id) \(status) \(count) \(time) \(shape)")
    }


    // Do not deliberately rotate through portrait between ordinary tablet
    // methods. The rotation scenario still launches in portrait and asserts
    // every edge. Keep the previous-process check and the stable target.
    static func prepareDevice(_ app:XCUIApplication,tablet:Bool,portrait:Bool,scenario:String)->Bool {
        if tablet && !portrait {
            probe(scenario,"prior","process",Int(app.state.rawValue))
            if app.state != .notRunning { app.terminate() }
            guard app.wait(for:.notRunning,timeout:10) else {
                XCTFail("\(scenario) initial cleanup: previous iPad fixture still running")
                return false
            }
        }
        return orient(portrait ? .portrait:.landscapeLeft,scenario:scenario)
    }

    static func axis(_ scenario:String,_ edge:Int,_ phase:Int,
                     _ requested:UIDeviceOrientation,_ actual:UIDeviceOrientation,
                     _ seconds:Double=0,_ frame:CGRect = .zero,_ lengths:[CGFloat]=[0,0,0,0]) {
        guard scenario=="testLandscapeOnPortraitLaunchAndRotation()" else { return }
        let ms=seconds.isFinite && seconds>=0 && seconds<86400 ? Int((seconds*1000).rounded()):0
        let values=([frame.width,frame.height]+lengths).map { x in
            x.isFinite && x>=0 && x<50000 ? String(Int((x*1000).rounded())):"-1"
        }.joined(separator:" ")
        print("READER_AXIS_V2 \(scenario) \(edge) \(phase) \(requested.rawValue) \(actual.rawValue) \(ms) \(values)")
    }

    static func rotated(_ scenario:String,_ edge:Int,_ phase:Int,
                        _ requested:UIDeviceOrientation,_ frame:CGRect,_ lengths:[CGFloat]=[0,0,0,0])->Bool {
        let actual=XCUIDevice.shared.orientation
        let size=frame.width.isFinite && frame.height.isFinite && frame.width>0 && frame.height>0
        axis(scenario,edge,actual != requested ? 6 : (size ? phase:7),requested,actual,0,frame,lengths)
        guard actual==requested, size else {
            XCTFail("Rotation changed edge=\(edge) requested=\(requested.rawValue) actual=\(actual.rawValue)")
            return false
        }
        return true
    }

    static func orient(_ requested:UIDeviceOrientation,scenario:String,edge:Int=0) -> Bool {
        let device=XCUIDevice.shared
        let initial=device.orientation
        axis(scenario,edge,0,requested,initial)
        if edge>0 || initial != requested { device.orientation=requested }
        let deadline=ProcessInfo.processInfo.systemUptime+5
        var observed:TimeInterval?
        repeat {
            let reading=device.orientation
            let now=ProcessInfo.processInfo.systemUptime
            if reading==requested && now<=deadline {
                if let first=observed {
                    if now-first>=0.9 {
                        axis(scenario,edge,1,requested,reading,now-(deadline-5))
                        return true
                    }
                } else { observed=now }
            } else { observed=nil }
            RunLoop.current.run(until:Date().addingTimeInterval(0.12))
        } while ProcessInfo.processInfo.systemUptime<deadline
        let last=device.orientation
        axis(scenario,edge,2,requested,last,ProcessInfo.processInfo.systemUptime-(deadline-5))
        XCTFail("\(scenario) device rotation did not settle requested=\(requested.rawValue) actual=\(last.rawValue)")
        return false
    }

    static func background(_ app:XCUIApplication,scenario:String) {
        let initial=app.state
        probe(scenario,"before","home",Int(initial.rawValue))
        guard initial == .runningForeground else {
            XCTFail("\(scenario) lost foreground before Home")
            return
        }
        XCUIDevice.shared.press(.home)
        let began=ProcessInfo.processInfo.systemUptime
        let deadline=began+10
        var samples=0
        repeat {
            let state=app.state
            let now=ProcessInfo.processInfo.systemUptime
            samples+=1
            if state == .runningBackground || state == .runningBackgroundSuspended {
                probe(scenario,"after","home",Int(state.rawValue),samples,now-began)
                return
            }
            if state == .notRunning { break }
            if samples==1 { probe(scenario,"waiting","home",Int(state.rawValue),samples,now-began) }
            RunLoop.current.run(until:Date().addingTimeInterval(0.12))
        } while ProcessInfo.processInfo.systemUptime<deadline
        let final=app.state
        probe(scenario,"timeout","home",Int(final.rawValue),samples,ProcessInfo.processInfo.systemUptime-began)
        XCTFail("\(scenario) Home did not preserve a background process state=\(final.rawValue) samples=\(samples)")
    }

    static func verify(_ app:XCUIApplication,key:String,scenario:String,
                       stage:(String)->Void,status:(String)->String) {
        // The first AX window may be a transient launch or keyboard window.
        // Require a window containing this launch's expected, real button.
        let content=app.windows.containing(.button,identifier:key).firstMatch
        guard content.waitForExistence(timeout:16) else {
            XCTFail(status("foreground but no accessibility window")+" no reader window containing \(key)")
            return
        }
        let deadline=ProcessInfo.processInfo.systemUptime+16
        var view=ReaderViewport()
        var stable:CGRect?
        repeat {
            guard app.state == .runningForeground else {
                XCTFail(status("lost foreground during window sampling"))
                return
            }
            let frame=content.exists ? content.frame:.zero
            if view.observe(frame) {
                stable=frame
                break
            }
            RunLoop.current.run(until:Date().addingTimeInterval(0.4))
        } while ProcessInfo.processInfo.systemUptime<deadline
        guard let area=stable else {
            XCTFail(status("unstable launch geometry")+" samples=\(view.count) last=\(view.last ?? .zero)")
            return
        }
        stage("geometry checked")
        guard let image=content.screenshot().image.cgImage else {
            XCTFail(status("missing first frame"))
            return
        }
        let width=image.width,height=image.height
        guard ReaderViewport.fits(area,width:width,height:height) else {
            XCTFail(status("first frame size mismatch")+" window=\(area) pixels=\(width)x\(height)")
            return
        }
        var bytes=[UInt8](repeating:0,count:96*48)
        let drawn=bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context=CGContext(data:buffer.baseAddress,width:96,height:48,bitsPerComponent:8,
                    bytesPerRow:96,space:CGColorSpaceCreateDeviceGray(),bitmapInfo:CGImageAlphaInfo.none.rawValue)
            else { return false }
            context.interpolationQuality = .high
            context.draw(image,in:CGRect(x:0,y:0,width:96,height:48))
            return true
        }
        let spread=ReaderViewport.interiorSpread(bytes)
        print("Reader viewport \(scenario) window=\(Int(area.width))x\(Int(area.height)) pixels=\(width)x\(height) spread=\(spread)")
        guard drawn && spread>10 else {
            XCTFail(status(drawn ? "blank first frame":"first frame sampling unavailable"))
            return
        }
        stage("first frame")
        // A displayed title may still be completing its first transition.
        // Observe the same live process without activating it or sending a tap.
        let firstCheck=ProcessInfo.processInfo.systemUptime
        let readyBy=firstCheck+6
        var firstSamples=0
        repeat {
            guard app.state == .runningForeground else {
                XCTFail(status("lost foreground before first control \(key)"))
                return
            }
            let actions=app.buttons.matching(identifier:key)
            guard actions.count==1 else {
                XCTFail(status("missing or duplicate first control \(key)"))
                return
            }
            let action=actions.element
            let target=action.frame
            firstSamples+=1
            let enabled=action.isEnabled
            let hit=enabled && action.isHittable
            let inside=area.insetBy(dx:-1,dy:-1).contains(target)
            // Bits: enabled, actual hit (untested if disabled), nonempty, inside the viewport.
            let gates=(enabled ? 1:0) + (hit ? 2:0) + (target.isEmpty ? 0:4) + (inside ? 8:0)
            let now=ProcessInfo.processInfo.systemUptime
            if enabled && hit && !target.isEmpty && inside {
                probe(scenario,"ready",key,gates,firstSamples,now-firstCheck,target)
                break
            }
            guard now<readyBy else {
                probe(scenario,"blocked",key,gates,firstSamples,now-firstCheck,target)
                XCTFail(status("first control blocked \(key)")+" gates=\(gates) samples=\(firstSamples) frame=\(target) window=\(area)")
                return
            }
            if firstSamples==1 { probe(scenario,"first",key,gates,firstSamples,now-firstCheck,target) }
            RunLoop.current.run(until:Date().addingTimeInterval(0.2))
        } while true
        guard app.state == .runningForeground && content.frame==area else {
            XCTFail(status("foreground or geometry changed after first frame"))
            return
        }
        stage("interactive")
    }
}


/// Device controls and identifiers follow the neutral reader smoke suite.
/// All screen changes below use the real hit target and verify a new state.
final class FairiesUITests: XCTestCase {
    // XCTest can abort the current method before Swift's defer runs. Register
    // cleanup before launch so a failed tap cannot poison the next case.
    override func setUp() {
        super.setUp()
        addTeardownBlock {
            await MainActor.run {
                let app = XCUIApplication()
                guard app.state != .notRunning else { return }
                app.terminate()
                XCTAssertTrue(app.wait(for:.notRunning,timeout:10),"Fixture failed to terminate after test")
            }
        }
    }

    @MainActor
    private final class Screen {
        private(set) var app=XCUIApplication()
        private var session: (arguments:[String], environment:[String:String])?
        let scenario:String
        init(focus:Bool=false, portrait:Bool=false, requests:Bool=false,
             test:StaticString = #function) {
            scenario=String(describing:test)
            guard ReaderLaunch.prepareDevice(app,tablet:UIDevice.current.userInterfaceIdiom == .pad,
                                             portrait:portrait,scenario:scenario) else { return }
            app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"]=UUID().uuidString
            app.launchArguments=["-SessionCheck","-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN",
                                 "-SpeechLocalMandarin","NO","-RendererFrameCounter","NO"]
            if focus { app.launchArguments.append("-FocusDown") }
            if requests { app.launchArguments.append("-RequestCheck") }
            launch(phase:"initial")
        }
        func launch(phase:String = "settings restart") {
            let started=ProcessInfo.processInfo.systemUptime
            func stage(_ value:String) {
                let elapsed=Int(ProcessInfo.processInfo.systemUptime-started)
                print("Reader phase \(scenario) \(phase) \(value) \(elapsed)s")
            }
            func status(_ stage:String) -> String {
                let state=app.state
                let elapsed=Int(ProcessInfo.processInfo.systemUptime-started)
                return "\(scenario) \(phase) \(stage) after \(elapsed)s state=\(state.rawValue) orientation=\(XCUIDevice.shared.orientation.rawValue)"
            }
            if let saved=session {
                // Rebind AX to the new process. Keep the profile and every
                // launch argument; never retry a failed launch or a user tap.
                guard app.wait(for:.notRunning,timeout:10) else {
                    XCTFail(status("restart requested while old process still active"))
                    return
                }
                settle(0.9)
                let fresh=XCUIApplication()
                fresh.launchEnvironment=saved.environment
                fresh.launchArguments=saved.arguments
                app=fresh
                XCTAssertEqual(app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"],
                               saved.environment["FAIRIES_SIMULATOR_PROFILE"])
                XCTAssertEqual(app.launchArguments,saved.arguments)
            } else {
                session=(app.launchArguments,app.launchEnvironment)
            }
            stage("launch")
            app.launch()
            guard app.wait(for:.runningForeground,timeout:10) else {
                XCTFail(status("app failed to reach foreground"))
                return
            }
            // A freshly booted tablet can be foreground before the AX window
            // exists. Keep the same process and profile. Do not replay taps.
            stage("foreground")
            settle(UIDevice.current.userInterfaceIdiom == .pad ? 0.9:0.3)
            guard app.state == .runningForeground else {
                XCTFail(status("lost foreground before window query"))
                return
            }
            stage("window query")
            let key = phase=="resume prompt relaunch" ? "resume-auto" : (phase=="initial" ? "start":"settings")
            ReaderLaunch.verify(app,key:key,scenario:scenario,stage:stage,status:status)
        }
        func close() {
            app.terminate()
            XCTAssertTrue(app.wait(for:.notRunning,timeout:10))
        }
        func object(_ key:String) -> XCUIElement {
            app.descendants(matching:.any).matching(identifier:key).firstMatch
        }
        @discardableResult
        func find(_ key:String,timeout:TimeInterval=10,
                  file:StaticString = #filePath,line:UInt = #line) -> XCUIElement {
            let item=object(key)
            XCTAssertTrue(item.waitForExistence(timeout:timeout),"Missing \(key)",file:file,line:line)
            return item
        }
        func absent(_ key:String,context:String = "",file:StaticString = #filePath,line:UInt = #line) {
            let item=object(key)
            let limit=Date().addingTimeInterval(3)
            var visible=item.exists
            while visible && Date() < limit {
                settle(0.1)
                visible=item.exists
            }
            XCTAssertFalse(visible,"Stale or underlying control \(key) \(context)",file:file,line:line)
        }
        func settle(_ seconds:TimeInterval) {
            RunLoop.current.run(until:Date().addingTimeInterval(seconds))
        }
        // Use frames already obtained from actual hit targets. This is a
        // local comparison, with no additional AX traversal per pair.
        func separate(_ controls:[String:CGRect], in viewport:CGRect,
                      file:StaticString = #filePath,line:UInt = #line) {
            let items=Array(controls)
            let window=viewport.insetBy(dx:-0.5,dy:-0.5)
            for (i,item) in items.enumerated() {
                let (name,frame)=item
                XCTAssertFalse(frame.isEmpty,name,file:file,line:line)
                XCTAssertTrue(window.contains(frame),"\(name) outside \(viewport): \(frame)",file:file,line:line)
                for other in items.dropFirst(i+1) {
                    let overlap=frame.intersection(other.value)
                    XCTAssertTrue(overlap.isEmpty || min(overlap.width,overlap.height)<=0.5,
                                  "\(name) overlaps \(other.key) by \(overlap)",file:file,line:line)
                }
            }
        }
        // Host-side diagnostics only. A timed observation is never a case outcome.
        func record(_ kind:String,from start:TimeInterval,samples:Int=1,drags:Int=0,waits:Int=0) {
            let elapsed=ProcessInfo.processInfo.systemUptime-start
            guard elapsed.isFinite,elapsed>=0,elapsed<86400,samples>=0,drags>=0,waits>=0 else { return }
            let us=Int((elapsed*1_000_000).rounded())
            print("AX_STEP_V1 \(scenario) \(kind) samples=\(samples) drags=\(drags) waits=\(waits) elapsed_us=\(us)")
        }
        func settingsPages() {
            let began=ProcessInfo.processInfo.systemUptime
            defer { record("pages",from:began) }
            // Visit every subsection, explicitly tapping selectors that were
            // not the page default. No settings, cloud permissions or media change.
            for (page,tabs) in [(0,[0,3]),(1,[1,2,4]),(2,[5,6])] {
                let pageID="third-settings-page-\(page)"
                let action=target(pageID,minSide:44)
                if !action.isSelected { action.tap() }
                XCTAssertTrue(find(pageID).isSelected,pageID)
                var areas=[pageID:action.frame]
                for item in tabs {
                    let tabID="settings-tab-\(item)"
                    let tab=target(tabID,minSide:44) { areas[tabID]=$0 }
                    if !tab.isSelected { tab.tap() }
                    XCTAssertTrue(find(tabID).isSelected,tabID)
                }
                separate(areas,in:app.windows.firstMatch.frame)
            }
            let status=find("cloud-sync-status")
            XCTAssertFalse(status.label.isEmpty)
            XCTAssertFalse(find("cloud-sync-now").isEnabled,"Unsigned neutral build must never sync")
        }
        func absentUnderPanel(_ inside:String,file:StaticString = #filePath,line:UInt = #line) {
            let began=ProcessInfo.processInfo.systemUptime
            var samples=0
            defer { record("under-panel",from:began,samples:samples,waits:max(0,samples-1)) }
            let identifiers=["menu-saves","menu-load","next-line"]
            let filter=NSPredicate(format:"identifier IN %@",identifiers as NSArray)
            let stale=app.descendants(matching:.any).matching(filter).firstMatch
            let limit=ProcessInfo.processInfo.systemUptime+3
            samples+=1
            var visible=stale.exists
            while visible && ProcessInfo.processInfo.systemUptime<limit {
                settle(0.1)
                samples+=1
                visible=stale.exists
            }
            if visible {
                let remaining=identifiers.filter { object($0).exists }
                XCTFail("Stale menu or reader under \(inside) last identifiers \(remaining)",file:file,line:line)
            }
        }
        func nestedMenuChecks(language:String="zh") {
            let captions=["zh": ["移到底部", "移到顶部"], "ja": ["下端へ移動", "上端へ移動"], "both": ["移到底部\n下端へ移動", "移到顶部\n上端へ移動"]]
            guard let words=captions[language] else { XCTFail("Unknown neutral language"); return }
            tap("menu-chronicle",minSide:44)
            tap("manage-works",minSide:44)
            find("files-report")
            absent("manage-works")
            tap("panel-done")
            target("manage-works",minSide:44)
            tap("panel-done")
            checkMenu()
            let help=object("menu-help")
            if !help.exists || !help.isHittable { find("menu-actions").swipeUp() }
            tap("menu-help",minSide:44)
            tap("help-opacity",minSide:44)
            var before=CGRect.zero
            let move=target("live-opacity-move",minSide:44) { before=$0 }
            XCTAssertEqual(move.label,words[0])
            let back=target("live-opacity-back",minSide:44)
            let reset=target("live-opacity-reset",minSide:44)
            separate(["move":before,"back":back.frame,"reset":reset.frame],in:app.windows.firstMatch.frame)
            move.tap()
            let moved=target("live-opacity-move",minSide:44)
            XCTAssertEqual(moved.label,words[1])
            let after=moved.frame
            XCTAssertGreaterThan(abs(after.midY-before.midY)+abs(after.midX-before.midX),12)
            tap("live-opacity-back",minSide:44)
            absent("live-opacity-move")
            tap("help-done",minSide:44)
            if !object("menu-saves").isHittable { find("menu-actions").swipeDown() }
            checkMenu()
        }
        @discardableResult
        func target(_ key:String,minSide:CGFloat=0,
                    file:StaticString = #filePath,line:UInt = #line,
                    measured:(CGRect)->Void = { _ in }) -> XCUIElement {
            let opening=["start","settings","resume-auto","restart-new"].contains(key)
            let title = key == "start" || key == "settings"
            var item:XCUIElement
            if title {
                // A launch decision can replace the title tree. The previous two
                // waits (10 + 12 seconds) stopped at a stale firstMatch before
                // the fresh, unique and hittable query ever ran on a cold phone.
                let deadline=Date().addingTimeInterval(22)
                guard let fresh=TitleGate.resolve(app,key:key,until:deadline) else {
                    XCTFail("Missing or occluded \(key) \(TitleGate.status(app,key:key))",file:file,line:line)
                    return object(key)
                }
                item=fresh
            } else {
                item=find(key,file:file,line:line)
            }
            let limit=Date().addingTimeInterval(opening ? 12 : 6)
            var hittable=item.isHittable
            var assertedFocus=false
            while !title && !hittable && Date() < limit {
                if opening && !assertedFocus && app.state == .runningForeground {
                    assertedFocus=true
                    app.activate()
                    XCTAssertTrue(app.wait(for:.runningForeground,timeout:10))
                }
                settle(0.2)
                let query=app.buttons.matching(identifier:key)
                item=query.count == 1 ? query.element:object(key)
                hittable=item.isHittable
            }
            let frame=item.frame
            XCTAssertFalse(frame.isEmpty,"Empty target \(key)",file:file,line:line)
            XCTAssertTrue(item.isEnabled,"Disabled \(key)",file:file,line:line)
            if !hittable {
                let diagnostics = item.value as? String ?? "-"
                let matches = app.descendants(matching:.any).matching(identifier:key).count
                let window=app.windows.firstMatch
                let viewport=window.exists ? window.frame:.zero
                let state=app.state.rawValue, angle=XCUIDevice.shared.orientation.rawValue
                let windows=app.windows.count
                let ids=["start","settings","resume-auto","restart-new","panel-done","next-line"]
                let controls=ids.map { id -> String in
                    let button=app.buttons[id]
                    if !button.exists { return "-" }
                    return button.isHittable ? "+" : "x"
                }.joined()
                let active=window.exists && window.isHittable
                let keyboard=app.keyboards.count
                let progress=app.progressIndicators.count
                let sheets=app.sheets.count
                if key == "rename-done" || key == "page-jump-go" || key == "file-edit-cancel" {
                    // Restrict diagnostics to geometry and known neutral prompts.
                    // Never print arbitrary input values or system alert text.
                    let alert=app.alerts.firstMatch
                    let kind:String
                    if !alert.exists { kind="none" }
                    else if alert.buttons.matching(identifier:key).firstMatch.exists { kind="editor" }
                    else if alert.staticTexts["无法完成操作"].exists { kind="file-error" }
                    else if alert.staticTexts["存档备注"].exists { kind="note" }
                    else { kind="external" }
                    let keyArea=keyboard==0 ? CGRect.zero:app.keyboards.firstMatch.frame
                    let input=app.textFields.firstMatch
                    let inputArea=input.exists ? input.frame:CGRect.zero
                    let overlap=frame.intersection(keyArea)
                    XCTFail("Editor \(key) blocked at \(frame) field=\(inputArea) keyboard=\(keyArea) overlap=\(overlap) alert=\(kind) windows=\(windows) window=\(viewport) type=\(item.elementType.rawValue) matches=\(matches)",file:file,line:line)
                    return item
                }
                XCTFail("Occluded \(key) \(frame) controls=\(controls) windows=\(windows) active=\(active) alerts=\(app.alerts.count) key=\(keyboard) load=\(progress) sheets=\(sheets) type=\(item.elementType.rawValue) matches=\(matches) \(diagnostics) window=\(viewport) orientation=\(angle) state=\(state)",file:file,line:line)
            }
            XCTAssertGreaterThanOrEqual(min(frame.width,frame.height)+0.1,minSide,key,file:file,line:line)
            measured(frame)
            return item
        }
        func tap(_ key:String,minSide:CGFloat=0, file:StaticString = #filePath,line:UInt = #line) {
            let action=target(key,minSide:minSide,file:file,line:line) { frame in
                ReaderLaunch.probe(self.scenario,"dispatch",key,0,Int(line),0,frame)
            }
            action.tap()
            ReaderLaunch.probe(scenario,"returned",key,0,Int(line))
        }
        func answer(_ key:String,file:StaticString = #filePath,line:UInt = #line) {
            let button = target(key,minSide:44,file:file,line:line)
            for id in ["confirm","cancel"] {
                let options = app.descendants(matching:.any).matching(identifier:id)
                XCTAssertEqual(options.count,1,"Expected a single \(id) action",file:file,line:line)
            }
            button.tap()
            absent("cancel",file:file,line:line)
            absent("confirm",file:file,line:line)
        }
        func caption(_ word:String,file:StaticString = #filePath,line:UInt = #line) {
            let test=NSPredicate(format:"identifier == %@ AND label CONTAINS %@","next-line",word)
            let item=app.descendants(matching:.any).matching(test).firstMatch
            if !item.waitForExistence(timeout:10) {
                let current=object("next-line")
                let plate=object("subtitle-text").exists ? object("subtitle-text") : object("history")
                let visible=current.exists ? current.label : "hidden"
                let bounds=plate.exists ? String(describing:plate.frame) : "absent"
                let input=plate.exists ? (plate.value as? String ?? "none") : "missing"
                XCTFail("Expected caption \(word) observed=\(visible) input=\(input) plate=\(bounds) transcript=\(object("current-transcript").exists)",file:file,line:line)
            } else {
                ReaderLaunch.probe(scenario,"observed","next-line",0,Int(line))
            }
        }
        func start() {
            tap("start")
            caption("清晨到站")
        }
        func checkMenu() {
            let began=ProcessInfo.processInfo.systemUptime
            defer { record("menu",from:began) }
            target("game-settings")
            target("menu-saves")
            absent("next-line")
        }
        func continueFromMenu() {
            let menu=object("menu-actions")
            if !object("panel-done").isHittable && menu.exists { menu.swipeUp() }
            tap("panel-done")
        }
        func relaunch() {
            close()
            launch(phase:"resume prompt relaunch")
            target("resume-auto")
            target("restart-new")
        }
    }

    @MainActor
    func testParentMenuAndDirectButtons() {
        continueAfterFailure=false
        FileHandle.standardOutput.write(Data("PR12M 1 594\n".utf8))
        let ui=Screen()
        defer { ui.close() }
        FileHandle.standardOutput.write(Data("PR12M 1 596\n".utf8))
        ui.tap("settings")
        FileHandle.standardOutput.write(Data("PR12M 1 597\n".utf8))
        ui.settingsPages()
        FileHandle.standardOutput.write(Data("PR12M 1 598\n".utf8))
        ui.tap("third-settings-page-1")
        FileHandle.standardOutput.write(Data("PR12M 1 599\n".utf8))
        XCTAssertTrue(ui.find("settings-tab-1").isSelected)
        FileHandle.standardOutput.write(Data("PR12M 1 600\n".utf8))
        ui.tap("panel-done")
        FileHandle.standardOutput.write(Data("PR12M 1 601\n".utf8))
        ui.absent("game-settings")
        FileHandle.standardOutput.write(Data("PR12M 1 602\n".utf8))
        ui.start()
        FileHandle.standardOutput.write(Data("PR12M 1 603\n".utf8))
        ui.tap("next-line")
        FileHandle.standardOutput.write(Data("PR12M 1 604\n".utf8))
        ui.caption("钟表校准")
        FileHandle.standardOutput.write(Data("PR12M 1 605\n".utf8))
        ui.tap("reader-menu")
        FileHandle.standardOutput.write(Data("PR12M 1 606\n".utf8))
        ui.checkMenu()
        for (key,inside) in [("game-settings","third-settings-page-0"),("menu-history","current-transcript"),
                             ("menu-speakers","settings-tab-3"),
                             ("menu-saves","switch-slots"),("menu-load","load-1"),("menu-library","chapter-search")] {
            FileHandle.standardOutput.write(Data("PR12M 1 610\n".utf8))
            var before=CGRect.zero
            let entry=ui.target(key,minSide:44) { before=$0 }
            let measureChapter = key == "menu-library" && inside == "chapter-search"
            let chapterPresent = measureChapter && ui.object(inside).exists
            let chapterStart = measureChapter ? ProcessInfo.processInfo.systemUptime : 0
            FileHandle.standardOutput.write(Data("PR12M 1 615\n".utf8))
            entry.tap()
            let chapterTap = measureChapter ? ProcessInfo.processInfo.systemUptime : 0
            FileHandle.standardOutput.write(Data("PR12M 1 617\n".utf8))
            let chapterFound = ui.object(inside).waitForExistence(timeout:10)
            if measureChapter {
                let end = ProcessInfo.processInfo.systemUptime
                let prefix = "AX_TOUCH_V1 menu-library chapter-search"
                let total = (end - chapterStart) * 1000
                if chapterStart >= 0 && chapterStart <= chapterTap && chapterTap <= end && total.isFinite {
                    let status = chapterPresent ? "stale" : (chapterFound ? "observed" : "timeout")
                    let durations = String(format:"tap_ms=%.3f wait_ms=%.3f total_ms=%.3f",
                        locale: Locale(identifier:"en_US_POSIX"),
                        (chapterTap - chapterStart) * 1000, (end - chapterTap) * 1000, total)
                    print("\(prefix) \(status) \(durations)")
                } else {
                    print("\(prefix) invalid")
                }
            }
            if !chapterFound {
                let checks=["menu-saves","menu-load","game-settings","panel-done","next-line",
                            "third-settings-page-0","settings-tab-0","current-transcript","cancel","confirm"]
                let visible=checks.filter { ui.object($0).exists }
                XCTFail("Menu \(key) at \(before) expected \(inside); active identifiers \(visible)")
                return
            }
            FileHandle.standardOutput.write(Data("PR12M 1 639\n".utf8))
            ui.absentUnderPanel(inside)
            if key=="menu-speakers" { XCTAssertTrue(ui.find("settings-tab-3").isSelected) }
            FileHandle.standardOutput.write(Data("PR12M 1 641\n".utf8))
            ui.tap("panel-done")
            FileHandle.standardOutput.write(Data("PR12M 1 642\n".utf8))
            ui.checkMenu()
        }
        FileHandle.standardOutput.write(Data("PR12M 1 644\n".utf8))
        ui.nestedMenuChecks()
        FileHandle.standardOutput.write(Data("PR12M 1 645\n".utf8))
        ui.continueFromMenu()
        FileHandle.standardOutput.write(Data("PR12M 1 646\n".utf8))
        ui.caption("钟表校准")
        FileHandle.standardOutput.write(Data("PR12M 1 647\n".utf8))
        ui.tap("classic-save")
        FileHandle.standardOutput.write(Data("PR12M 1 648\n".utf8))
        ui.find("save-1")
        FileHandle.standardOutput.write(Data("PR12M 1 649\n".utf8))
        ui.tap("panel-done")
        FileHandle.standardOutput.write(Data("PR12M 1 650\n".utf8))
        ui.caption("钟表校准")
        FileHandle.standardOutput.write(Data("PR12M 1 651\n".utf8))
        ui.absent("game-settings")
        FileHandle.standardOutput.write(Data("PR12M 1 652\n".utf8))
        ui.tap("reader-menu")
        FileHandle.standardOutput.write(Data("PR12M 1 653\n".utf8))
        ui.tap("game-settings")
        FileHandle.standardOutput.write(Data("PR12M 1 654\n".utf8))
        ui.tap("panel-done")
        FileHandle.standardOutput.write(Data("PR12M 1 655\n".utf8))
        ui.checkMenu()
        let parentWindows=ui.app.windows.containing(.button,identifier:"menu-saves")
        FileHandle.standardOutput.write(Data("PR12M 1 657\n".utf8))
        guard parentWindows.count==1 else { XCTFail("Missing or ambiguous parent window"); return }
        let parentFrame=parentWindows.element.frame
        FileHandle.standardOutput.write(Data("PR12M 1 659\n".utf8))
        guard parentFrame.width>parentFrame.height,parentFrame.height>0 else {
            XCTFail("Invalid parent window"); return
        }
        FileHandle.standardOutput.write(Data("PR12M 1 662\n".utf8))
        parentWindows.element.coordinate(withNormalizedOffset:CGVector(dx:0.043,dy:0.16)).tap()
        FileHandle.standardOutput.write(Data("PR12M 1 663\n".utf8))
        ui.caption("钟表校准")
        FileHandle.standardOutput.write(Data("PR12M 1 664\n".utf8))
        ui.absent("game-settings")

        // First margin tap cancels only the pending prompt, second closes
        // the menu. Neither tap should advance the session or make a save.
        let w=parentFrame.width, h=parentFrame.height
        let horizontal=(w-h*16/9)/2
        let vertical=(h-w*9/16)/2
        FileHandle.standardOutput.write(Data("PR12M 1 671\n".utf8))
        guard horizontal>50 || vertical>58 else { XCTFail("No testable margin"); return }
        let margin=horizontal>50
            ? CGVector(dx:1-0.64*horizontal/w,dy:0.19)
            : CGVector(dx:0.43,dy:0.71*vertical/h)
        FileHandle.standardOutput.write(Data("PR12M 1 675\n".utf8))
        ui.tap("reader-menu")
        FileHandle.standardOutput.write(Data("PR12M 1 676\n".utf8))
        ui.tap("quick-save")
        FileHandle.standardOutput.write(Data("PR12M 1 677\n".utf8))
        ui.target("cancel",minSide:44)
        let promptWindows=ui.app.windows.containing(.button,identifier:"cancel")
        FileHandle.standardOutput.write(Data("PR12M 1 679\n".utf8))
        guard promptWindows.count==1,promptWindows.element.frame==parentFrame else {
            XCTFail("Unstable quick-save window"); return
        }
        FileHandle.standardOutput.write(Data("PR12M 1 682\n".utf8))
        promptWindows.element.coordinate(withNormalizedOffset:margin).tap()
        FileHandle.standardOutput.write(Data("PR12M 1 683\n".utf8))
        ui.absent("cancel")
        FileHandle.standardOutput.write(Data("PR12M 1 684\n".utf8))
        ui.absent("confirm")
        FileHandle.standardOutput.write(Data("PR12M 1 685\n".utf8))
        ui.checkMenu()
        FileHandle.standardOutput.write(Data("PR12M 1 686\n".utf8))
        XCTAssertFalse(ui.find("quick-load").isEnabled)
        FileHandle.standardOutput.write(Data("PR12M 1 687\n".utf8))
        guard parentWindows.count==1,parentWindows.element.frame==parentFrame else {
            XCTFail("Unstable returned parent window"); return
        }
        FileHandle.standardOutput.write(Data("PR12M 1 690\n".utf8))
        parentWindows.element.coordinate(withNormalizedOffset:margin).tap()
        FileHandle.standardOutput.write(Data("PR12M 1 691\n".utf8))
        ui.caption("钟表校准")
        FileHandle.standardOutput.write(Data("PR12M 1 692\n".utf8))
        ui.absent("game-settings")
        FileHandle.standardOutput.write(Data("PR12M 1 693\n".utf8))
    }

    @MainActor
    func testLandscapeOnPortraitLaunchAndRotation() {
        continueAfterFailure=false
        let ui=Screen(portrait:true)
        defer { ui.close() }
        ui.start()
        ui.tap("next-line")
        ui.caption("钟表校准")
        let window=ui.app.windows.firstMatch
        let tablet=min(window.frame.width,window.frame.height)>700
        var prior:CGFloat?
        var edge=0
        for direction in [UIDeviceOrientation.portrait, .landscapeLeft, .portraitUpsideDown, .landscapeRight, .portrait] {
            edge+=1
            guard ReaderLaunch.orient(direction,scenario:ui.scenario,edge:edge),
                  ReaderLaunch.rotated(ui.scenario,edge,3,direction,window.frame) else { return }
            let keys=["classic-save","classic-load","automatic","hide","reader-menu","previous-line","next-line",
                      "export-png","playback-rate"]
            var areas=[String:CGRect]()
            for key in keys { areas[key]=ui.target(key,minSide:44).frame }
            let bar=areas["classic-save"]!,option=areas["reader-menu"]!
            let left=areas["previous-line"]!,right=areas["next-line"]!
            let sizes=[abs(right.midX-left.midX),abs(right.midY-left.midY),
                       max(abs(option.midX-bar.midX),abs(option.midY-bar.midY)),
                       max(abs(left.midX-bar.midX),abs(left.midY-bar.midY))]
            guard ReaderLaunch.rotated(ui.scenario,edge,4,direction,window.frame,sizes) else { return }
            ui.separate(areas,in:window.frame)
            let back=areas["previous-line"]!,next=areas["next-line"]!
            let dx=abs(next.midX-back.midX),dy=abs(next.midY-back.midY)
            let span=max(dx,dy)
            if tablet {
                // A resizable iPad window can expose rotated screen axes. Prove
                // the controls still span its long side and do not letterbox.
                let save=areas["classic-save"]!,menu=areas["reader-menu"]!
                let length=max(abs(menu.midX-save.midX),abs(menu.midY-save.midY))
                let depth=max(abs(back.midX-save.midX),abs(back.midY-save.midY))
                XCTAssertGreaterThan(length,1000)
                XCTAssertGreaterThan(depth,705)
                XCTAssertGreaterThan(length/depth,1.3)
                XCTAssertEqual(span,length,accuracy:30)
                XCTAssertLessThan(min(dx,dy),2.5)
            } else {
                XCTAssertGreaterThan(window.frame.width,window.frame.height)
                XCTAssertGreaterThan(dx,window.frame.width*0.65)
            }
            if let prior { XCTAssertEqual(prior,span,accuracy:4) }
            prior=span
            ui.caption("钟表校准")
            guard ReaderLaunch.rotated(ui.scenario,edge,5,direction,window.frame,sizes) else { return }
        }
        ui.tap("previous-line")
        ui.caption("清晨到站")
        ui.tap("next-line")
        ui.caption("钟表校准")
        ui.tap("reader-menu")
        ui.checkMenu()
    }

    @MainActor
    func testTapSwipesAndAutomaticStopsAtChoice() {
        continueAfterFailure=false
        FileHandle.standardOutput.write(Data("PR12M 3 756\n".utf8))
        let ui=Screen()
        defer { ui.close() }
        FileHandle.standardOutput.write(Data("PR12M 3 758\n".utf8))
        ui.start()
        let window=ui.app.windows.firstMatch
        let middle=window.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.42))
        FileHandle.standardOutput.write(Data("PR12M 3 761\n".utf8))
        middle.tap()
        FileHandle.standardOutput.write(Data("PR12M 3 762\n".utf8))
        ui.caption("钟表校准")
        FileHandle.standardOutput.write(Data("PR12M 3 763\n".utf8))
        window.swipeRight()
        FileHandle.standardOutput.write(Data("PR12M 3 764\n".utf8))
        ui.caption("清晨到站")
        FileHandle.standardOutput.write(Data("PR12M 3 765\n".utf8))
        window.swipeLeft()
        FileHandle.standardOutput.write(Data("PR12M 3 766\n".utf8))
        ui.caption("钟表校准")
        let plateKey=ui.object("subtitle-text").exists ? "subtitle-text" : "history"
        // Text-only profile has no picture. Test the real export button and
        // its safe rejection. Pixel and Photos checks run on a separate fixture.
        let noArt=ui.app.staticTexts["当前没有可保存的场景图。"]
        FileHandle.standardOutput.write(Data("PR12M 3 771\n".utf8))
        ui.tap("export-png",minSide:44)
        FileHandle.standardOutput.write(Data("PR12M 3 772\n".utf8))
        XCTAssertTrue(noArt.waitForExistence(timeout:3),"Empty scene export must be explained")
        FileHandle.standardOutput.write(Data("PR12M 3 773\n".utf8))
        XCTAssertFalse(ui.app.alerts.firstMatch.exists,"An empty scene requested photo access")
        FileHandle.standardOutput.write(Data("PR12M 3 774\n".utf8))
        let plate=ui.target(plateKey,minSide:44)
        FileHandle.standardOutput.write(Data("PR12M 3 775\n".utf8))
        XCTAssertEqual(plate.elementType,.button)
        FileHandle.standardOutput.write(Data("PR12M 3 776\n".utf8))
        XCTAssertTrue(plate.label.contains("钟表校准"))
        let blank=plate.coordinate(withNormalizedOffset:CGVector(dx:0.6,dy:0.78))
        FileHandle.standardOutput.write(Data("PR12M 3 778\n".utf8))
        blank.tap()
        FileHandle.standardOutput.write(Data("PR12M 3 779\n".utf8))
        ui.find("current-transcript")
        FileHandle.standardOutput.write(Data("PR12M 3 780\n".utf8))
        ui.tap("panel-done")
        FileHandle.standardOutput.write(Data("PR12M 3 781\n".utf8))
        ui.caption("钟表校准")
        FileHandle.standardOutput.write(Data("PR12M 3 782\n".utf8))
        ui.target(plateKey).swipeRight()
        FileHandle.standardOutput.write(Data("PR12M 3 783\n".utf8))
        ui.caption("清晨到站")
        FileHandle.standardOutput.write(Data("PR12M 3 784\n".utf8))
        ui.absent("current-transcript")
        FileHandle.standardOutput.write(Data("PR12M 3 785\n".utf8))
        ui.target(plateKey).swipeLeft()
        FileHandle.standardOutput.write(Data("PR12M 3 786\n".utf8))
        ui.caption("钟表校准")
        FileHandle.standardOutput.write(Data("PR12M 3 787\n".utf8))
        ui.absent("current-transcript")
        // Also exercise slow short strokes entirely inside the plate. On
        // phones these leave very little travel after the pan threshold.
        for right in [true,false] {
            FileHandle.standardOutput.write(Data("PR12M 3 791\n".utf8))
            let lane=ui.target(plateKey,minSide:44)
            let span=min(0.72,48/lane.frame.width)
            let dx=right ? span/2 : -span/2
            let from=lane.coordinate(withNormalizedOffset:CGVector(dx:0.5-dx,dy:0.5))
            let to=lane.coordinate(withNormalizedOffset:CGVector(dx:0.5+dx,dy:0.5))
            FileHandle.standardOutput.write(Data("PR12M 3 796\n".utf8))
            from.press(forDuration:0.08,thenDragTo:to)
            FileHandle.standardOutput.write(Data("PR12M 3 797\n".utf8))
            ui.caption(right ? "清晨到站" : "钟表校准")
            FileHandle.standardOutput.write(Data("PR12M 3 798\n".utf8))
            ui.absent("current-transcript")
        }
        FileHandle.standardOutput.write(Data("PR12M 3 800\n".utf8))
        let side=ui.target(plateKey,minSide:44)
        if side.frame.width <= 112 && window.frame.maxX - side.frame.maxX < 14 {
            // Start inside the button, between the outer bezel and the
            // broader scene exclusion. Turn once in each direction.
            ui.tap("previous-line")
            ui.caption("清晨到站")
            let lane=ui.target(plateKey,minSide:44)
            let from=lane.coordinate(withNormalizedOffset:CGVector(dx:0.94,dy:0.50))
            let to=lane.coordinate(withNormalizedOffset:CGVector(dx:0.27,dy:0.52))
            from.press(forDuration:0.08,thenDragTo:to)
            ui.caption("钟表校准")
            ui.absent("current-transcript")
        }
        FileHandle.standardOutput.write(Data("PR12M 3 813\n".utf8))
        ui.tap("hide")
        FileHandle.standardOutput.write(Data("PR12M 3 814\n".utf8))
        ui.absent("reader-menu")
        FileHandle.standardOutput.write(Data("PR12M 3 815\n".utf8))
        ui.absent("export-png")
        FileHandle.standardOutput.write(Data("PR12M 3 816\n".utf8))
        ui.absent(plateKey)
        FileHandle.standardOutput.write(Data("PR12M 3 817\n".utf8))
        middle.tap()
        FileHandle.standardOutput.write(Data("PR12M 3 818\n".utf8))
        ui.caption("钟表校准")
        FileHandle.standardOutput.write(Data("PR12M 3 819\n".utf8))
        ui.target("export-png",minSide:44)
        FileHandle.standardOutput.write(Data("PR12M 3 820\n".utf8))
        ui.target(plateKey,minSide:44)
        FileHandle.standardOutput.write(Data("PR12M 3 821\n".utf8))
        ui.tap("automatic")
        FileHandle.standardOutput.write(Data("PR12M 3 822\n".utf8))
        ui.find("choice-0",timeout:18)
        FileHandle.standardOutput.write(Data("PR12M 3 823\n".utf8))
        ui.settle(1.8)
        FileHandle.standardOutput.write(Data("PR12M 3 824\n".utf8))
        XCTAssertFalse(ui.target("choice-0",minSide:44).isSelected)
        FileHandle.standardOutput.write(Data("PR12M 3 825\n".utf8))
        XCTAssertFalse(ui.target("choice-1",minSide:44).isSelected)
        FileHandle.standardOutput.write(Data("PR12M 3 826\n".utf8))
        ui.tap("choice-0")
        FileHandle.standardOutput.write(Data("PR12M 3 827\n".utf8))
        ui.caption("北塔见日出")
        FileHandle.standardOutput.write(Data("PR12M 3 828\n".utf8))
        XCTAssertEqual(ui.target("automatic").label,"自动")
        FileHandle.standardOutput.write(Data("PR12M 3 829\n".utf8))
        ui.settle(1.6)
        FileHandle.standardOutput.write(Data("PR12M 3 830\n".utf8))
        ui.caption("北塔见日出")
        FileHandle.standardOutput.write(Data("PR12M 3 831\n".utf8))
    }

    @MainActor
    func testFocusedChoiceDoesNotOverrideTouch() {
        continueAfterFailure=false
        // Only the first Down event is injected into the normal key handler.
        // No option, subpanel, or navigation action is dispatched by the shim.
        let ui=Screen(focus:true)
        defer { ui.close() }
        ui.start()
        ui.tap("next-line")
        ui.caption("钟表校准")
        ui.tap("next-line")
        ui.caption("请选择观测塔")
        ui.tap("next-line")
        let first=ui.target("choice-0",minSide:44)
        let other=ui.target("choice-1",minSide:44)
        XCTAssertTrue(first.isSelected)
        XCTAssertFalse(other.isSelected)
        XCTAssertTrue(first.frame.intersection(other.frame).isEmpty)
        XCTAssertTrue(first.label.contains("北塔") && other.label.contains("南塔"))
        other.tap()
        ui.caption("南塔见海面")
        ui.absent("choice-0")
    }

    @MainActor
    func testRouteReplayRestoresCatalogueAndOriginalLine() {
        continueAfterFailure=false
        let ui=Screen()
        defer { ui.close() }
        ui.start()
        ui.tap("next-line")
        ui.caption("钟表校准")
        ui.tap("reader-menu")
        ui.tap("menu-library")
        let search=ui.app.textFields["chapter-search"]
        XCTAssertTrue(search.waitForExistence(timeout:8))
        let backFrame=ui.target("panel-done").frame
        let term="785239154"
        search.tap()
        search.typeText(term)
        let empty=ui.target("chapter-search-empty")
        XCTAssertEqual(search.value as? String,term)
        let keyboard=ui.app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout:3),"Software keyboard was not exercised")
        let during=ui.target("panel-done").frame
        XCTAssertEqual(during.midX,backFrame.midX,accuracy:2)
        XCTAssertEqual(during.midY,backFrame.midY,accuracy:2)
        XCTAssertEqual(during.height,backFrame.height,accuracy:2)
        XCTAssertEqual(during.width,backFrame.width,accuracy:2)
        XCTAssertTrue(search.frame.intersection(keyboard.frame).isEmpty)
        XCTAssertTrue(during.intersection(keyboard.frame).isEmpty)
        empty.tap()
        let stop=Date().addingTimeInterval(4)
        while keyboard.exists && Date() < stop { ui.settle(0.1) }
        XCTAssertFalse(keyboard.exists,"Tapping outside search left the keyboard visible")
        XCTAssertEqual(search.value as? String,term,"Dismissing input cleared the search")
        ui.tap("chapter-search-clear",minSide:44)
        ui.tap("chapter-scenes-station",minSide:44)
        ui.absent("chapter-search")
        XCTAssertTrue(ui.target("chapter-route-catalog-north",minSide:44).label.contains("NORTH"))
        XCTAssertTrue(ui.target("chapter-route-catalog-south",minSide:44).label.contains("SOUTH"))
        ui.tap("chapter-scenes-back")
        ui.find("chapter-search")
        ui.tap("chapter-scenes-station")
        for (route,ending) in [("chapter-route-catalog-north","北塔见日出"),("chapter-route-catalog-south","南塔见海面")] {
            ui.tap(route)
            ui.caption("清晨到站")
            ui.tap("next-line")
            ui.caption("钟表校准")
            ui.tap("next-line")
            ui.caption("请选择观测塔")
            ui.tap("next-line")
            ui.caption(ending)
            ui.absent("choice-0")
            ui.tap("next-line")
            ui.target(route)
            ui.target("chapter-scenes-back")
        }
        ui.tap("chapter-scenes-back")
        ui.tap("panel-done")
        ui.checkMenu()
        ui.continueFromMenu()
        ui.caption("钟表校准")
    }

    @MainActor
    func testNormalAndQuickSaveIsolation() {
        continueAfterFailure=false
        let ui=Screen()
        defer { ui.close() }
        ui.start()
        ui.tap("reader-menu")
        XCTAssertFalse(ui.find("quick-load").isEnabled)
        ui.tap("quick-save")
        ui.answer("cancel")
        XCTAssertFalse(ui.find("quick-load").isEnabled)
        ui.tap("quick-save")
        ui.answer("confirm")
        ui.caption("清晨到站")
        ui.tap("next-line")
        ui.caption("钟表校准")
        ui.tap("classic-save")
        func enterPage(_ page:String) {
            ui.tap("pick-page")
            let entry=ui.app.descendants(matching:.any).matching(NSPredicate(
                format:"identifier == %@ OR label == %@","type-page","输入页码…")).firstMatch
            XCTAssertTrue(entry.waitForExistence(timeout:6) && entry.isHittable)
            entry.tap()
            let editor=ui.app.textFields["page-jump-field"]
            XCTAssertTrue(editor.waitForExistence(timeout:6))
            editor.tap()
            let go=ui.find("page-jump-go")
            XCTAssertFalse(go.isEnabled,"Blank page must not travel")
            let cancel=ui.target("file-edit-cancel",minSide:44)
            let keyboard=ui.app.keyboards.firstMatch
            XCTAssertTrue(keyboard.waitForExistence(timeout:3),"Numeric software keyboard did not appear")
            let buttons=["field":editor.frame,"go":go.frame,"cancel":cancel.frame]
            let keyArea=keyboard.frame
            ui.separate(buttons,in:ui.app.windows.firstMatch.frame)
            for (name,frame) in buttons {
                XCTAssertTrue(frame.intersection(keyArea).isEmpty,"Software keyboard covers "+name)
            }
            editor.typeText(page)
            XCTAssertEqual(editor.value as? String,page)
            ui.absent("save-1")
            ui.absent("save-19")
        }
        enterPage("0")
        XCTAssertFalse(ui.find("page-jump-go").isEnabled)
        ui.tap("file-edit-cancel",minSide:44)
        ui.absent("page-jump-field")
        ui.target("save-1")
        enterPage("２")
        ui.tap("page-jump-go",minSide:44)
        ui.absent("page-jump-field")
        ui.target("save-19")
        ui.tap("previous-page")
        ui.tap("save-1")
        let note=ui.app.textFields["slot-comment-field"]
        XCTAssertTrue(note.waitForExistence(timeout:10))
        ui.absent("save-1")
        ui.absent("save-2")
        note.tap()
        // On iPad the note moves above the keyboard when it obtains focus.
        // Wait for this actual layout transition, never replay the keystrokes.
        let keyboard=ui.app.keyboards.firstMatch
        let count=ui.find("slot-comment-length")
        let keep=ui.target("save-and-stay",minSide:44)
        XCTAssertTrue(keyboard.waitForExistence(timeout:5),"No keyboard after focusing the note")
        let readyBy=Date().addingTimeInterval(5)
        var settled=false
        while Date() < readyBy {
            let row=note.frame, keys=keyboard.frame, button=keep.frame
            ui.settle(0.12)
            if !keys.isEmpty, !row.isEmpty, note.isHittable, keep.isHittable,
               keyboard.frame == keys, note.frame == row, keep.frame == button,
               row.intersection(keys).isEmpty, button.intersection(keys).isEmpty {
                settled=true
                break
            }
        }
        XCTAssertTrue(settled,"Note and keyboard did not settle: field=\(note.frame) keep=\(keep.frame) keyboard=\(keyboard.frame)")
        XCTAssertEqual(count.label,"0/84","A fresh slot must start empty")
        let text="726489"
        note.typeText(text)
        // The field's AX snapshot and the SwiftUI draft are independent.
        // Require both to agree exactly before exercising the real save path.
        let initial=note.value as? String
        let initialCount=count.label
        var current=initial, bound=initialCount
        let deliveredBy=Date().addingTimeInterval(4)
        while (current != text || bound != "6/84") && Date() < deliveredBy {
            ui.settle(0.08)
            current=note.value as? String
            bound=count.label
        }
        let trace="firstAX=\(initial?.count ?? -1) firstDraft=\(initialCount) lastAX=\(current?.count ?? -1) lastDraft=\(bound) keyboard=\(keyboard.exists) field=\(note.isHittable)"
        XCTAssertEqual(current,text,"Single burst was not reflected by the field. "+trace)
        XCTAssertEqual(bound,"6/84","Actual save draft did not receive six digits. "+trace)
        XCTAssertTrue(keyboard.exists,"Focus left the note during the burst. "+trace)
        XCTAssertTrue(keep.frame.intersection(keyboard.frame).isEmpty,"Soft keyboard covers the save button")
        keep.tap()
        ui.absent("slot-comment-field")
        let slot=ui.target("save-1",minSide:44)
        XCTAssertTrue((slot.value as? String ?? "").contains(text))
        XCTAssertFalse((ui.find("save-2").value as? String ?? "").contains(text))
        ui.tap("save-1")
        XCTAssertTrue(note.waitForExistence(timeout:8))
        XCTAssertEqual(note.value as? String,text)
        ui.tap("cancel",minSide:44)
        ui.absent("slot-comment-field")
        ui.tap("save-1")
        XCTAssertTrue(note.waitForExistence(timeout:8))
        XCTAssertEqual(note.value as? String,text)
        ui.tap("confirm")
        ui.caption("钟表校准")
        ui.tap("next-line")
        ui.caption("请选择观测塔")
        ui.tap("reader-menu")
        ui.tap("quick-load")
        ui.answer("cancel")
        ui.checkMenu()
        ui.tap("quick-load")
        ui.answer("confirm")
        ui.caption("清晨到站")
        ui.tap("classic-load")
        ui.tap("load-1")
        ui.target("confirm",minSide:44)
        ui.absent("load-1")
        ui.tap("confirm")
        ui.caption("钟表校准")
    }

    @MainActor
    func testResumeAndRestartBothArchiveProgress() {
        continueAfterFailure=false
        let ui=Screen()
        defer { ui.close() }
        ui.start()
        ui.tap("next-line")
        ui.caption("钟表校准")
        ui.tap("history",minSide:44)
        ui.find("current-transcript")
        ui.tap("panel-done")
        ui.caption("钟表校准")
        ui.relaunch()
        ui.tap("resume-auto")
        ui.caption("钟表校准")
        ui.tap("next-line")
        ui.caption("请选择观测塔")
        ui.settle(0.4)
        ui.relaunch()
        ui.tap("restart-new")
        ui.caption("清晨到站")
        ui.tap("classic-load")
        let first=ui.target("load-1")
        ui.target("load-2")
        let details=first.value as? String ?? ""
        let stamp=#"[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}"#
        XCTAssertTrue(details.contains("钟楼"),"Archived location missing")
        guard let time=details.range(of:stamp,options:.regularExpression) else {
            XCTFail("Archived timestamp missing")
            return
        }
        let savedClock=String(details[time])
        ui.tap("rename-mode",minSide:44)
        let marked=NSPredicate(format:"identifier == %@ AND label CONTAINS %@", "rename-mode","取消")
        let mode=ui.app.buttons.matching(marked).firstMatch
        guard mode.waitForExistence(timeout:8) else {
            XCTFail("Rename mode not entered after tapping the header")
            return
        }
        ui.tap("load-1")
        // The inline editor owns all actions until cancel or commit.
        let field=ui.app.textFields["save-name"]
        XCTAssertTrue(field.waitForExistence(timeout:10))
        XCTAssertEqual(field.value as? String,savedClock)
        ui.absent("load-1")
        ui.absent("rename-mode")
        ui.tap("file-edit-cancel",minSide:44)
        ui.absent("save-name")
        XCTAssertTrue(mode.waitForExistence(timeout:8),"Cancel left rename mode")
        XCTAssertEqual(ui.target("load-1").value as? String,details,"Cancel changed the archived slot")
        ui.tap("load-1")
        guard field.waitForExistence(timeout:12) else {
            let title=ui.app.staticTexts["修改存档名称"].exists
            let confirm=ui.object("confirm").exists
            let role=ui.object("save-name").exists
            let card=ui.object("load-1")
            let available=card.exists && card.isHittable
            XCTFail("Rename field missing mode=\(mode.exists) title=\(title) alerts=\(ui.app.alerts.count) sheets=\(ui.app.sheets.count) role=\(role) load=\(confirm) card=\(available) windows=\(ui.app.windows.count)")
            return
        }
        XCTAssertEqual(ui.app.textFields.count,1)
        XCTAssertTrue(field.isHittable && field.isEnabled,"Rename field is unavailable")
        XCTAssertEqual(field.value as? String,savedClock,"Wrong slot name before typing")
        field.tap()
        let renameKeyboard=ui.app.keyboards.firstMatch
        XCTAssertTrue(renameKeyboard.waitForExistence(timeout:3),"Rename keyboard not visible")
        let beforeTyping=ui.target("rename-done",minSide:44).frame
        let cancelArea=ui.target("file-edit-cancel",minSide:44).frame
        let tag="964285"
        field.typeText(tag)
        XCTAssertTrue((field.value as? String ?? "").contains(tag),"Name did not reach the input")
        let finish=ui.target("rename-done",minSide:44)
        XCTAssertTrue(finish.isHittable && finish.isEnabled,"Rename confirmation is unavailable")
        let keyboardArea=renameKeyboard.frame
        let editing=["rename":field.frame,"ok":finish.frame,"cancel":cancelArea]
        ui.separate(editing,in:ui.app.windows.firstMatch.frame)
        for (id,rect) in editing {
            XCTAssertTrue(rect.intersection(keyboardArea).isEmpty,"Rename keyboard covers "+id)
        }
        XCTAssertEqual(finish.frame.minX,beforeTyping.minX,accuracy:1)
        XCTAssertEqual(finish.frame.minY,beforeTyping.minY,accuracy:1)
        finish.tap()
        ui.absent("save-name")
        ui.absent("rename-done")
        let key=NSPredicate(format:"identifier == %@ AND label CONTAINS %@", "load-1",tag)
        var named=ui.app.descendants(matching:.any).matching(key).firstMatch
        XCTAssertTrue(named.waitForExistence(timeout:10),"Rename did not reach the card")
        ui.tap("panel-done")
        ui.caption("清晨到站")
        ui.tap("classic-load")
        XCTAssertTrue(named.waitForExistence(timeout:10),"Name lost when returning to load")
        let renamed=named.value as? String ?? ""
        XCTAssertTrue(renamed.contains(savedClock) && renamed.contains("钟楼"))
        ui.tap("panel-done")
        ui.caption("清晨到站")
        ui.relaunch()
        ui.tap("resume-auto")
        ui.caption("清晨到站")
        ui.tap("classic-load")
        named=ui.app.descendants(matching:.any).matching(key).firstMatch
        XCTAssertTrue(named.waitForExistence(timeout:10),"Renamed slot missing after restart")
        XCTAssertEqual(named.value as? String,renamed,"Restart changed the archived card")
        ui.tap("delete-mode")
        ui.tap("load-2")
        ui.target("cancel",minSide:44)
        ui.absent("load-2")
        ui.answer("cancel")
        ui.target("load-2")
        ui.tap("load-2")
        ui.answer("confirm")
        let cleared=ui.find("load-2")
        XCTAssertFalse(cleared.isEnabled,"Deleted slot still loadable")
        XCTAssertTrue(cleared.label.contains("空白"))
        XCTAssertTrue(named.exists && named.isEnabled)
        ui.tap("load-1")
        ui.tap("confirm")
        ui.caption("钟表校准")
    }

    @MainActor
    func testReplayHistoryAndAutomaticRequestMissingClips() {
        continueAfterFailure=false
        FileHandle.standardOutput.write(Data("PR12M 8 1185\n".utf8))
        let ui=Screen(requests:true)
        defer { ui.close() }
        // The sample has two known keys, and intentionally no playable files.
        // Observe the actual failed lookup, never a simulated success or sound.
        func received(_ event:String, history:Bool=false,
                      file:StaticString = #filePath,line:UInt = #line) {
            let key=history ? "history-feedback" : "playback-rate"
            let check=NSPredicate(format:"identifier == %@ AND value CONTAINS %@",key,"|"+event+"!")
            let item=ui.app.descendants(matching:.any).matching(check).firstMatch
            XCTAssertTrue(item.waitForExistence(timeout:9),"Missing playback callback "+event,
                          file:file,line:line)
            let snapshot = item.value as? String ?? ""
            if history {
                XCTAssertEqual(snapshot, "|"+event+"!", file:file, line:line)
            } else {
                XCTAssertTrue(snapshot.hasSuffix("|"+event+"!"), file:file, line:line)
            }
        }
        FileHandle.standardOutput.write(Data("PR12M 8 1203\n".utf8))
        ui.start()
        FileHandle.standardOutput.write(Data("PR12M 8 1204\n".utf8))
        received("1-probeA-page-100")
        FileHandle.standardOutput.write(Data("PR12M 8 1205\n".utf8))
        ui.tap("replay",minSide:44)
        FileHandle.standardOutput.write(Data("PR12M 8 1206\n".utf8))
        received("2-probeA-pageBlocked-100")
        FileHandle.standardOutput.write(Data("PR12M 8 1207\n".utf8))
        ui.tap("next-line")
        FileHandle.standardOutput.write(Data("PR12M 8 1208\n".utf8))
        ui.caption("钟表校准")
        FileHandle.standardOutput.write(Data("PR12M 8 1209\n".utf8))
        received("3-probeB-page-100")
        FileHandle.standardOutput.write(Data("PR12M 8 1210\n".utf8))
        ui.tap("history",minSide:44)
        FileHandle.standardOutput.write(Data("PR12M 8 1211\n".utf8))
        ui.tap("history-replay-current",minSide:44)
        FileHandle.standardOutput.write(Data("PR12M 8 1212\n".utf8))
        received("4-probeB-historyBlocked-100",history:true)
        FileHandle.standardOutput.write(Data("PR12M 8 1213\n".utf8))
        ui.tap("history-line-0",minSide:44)
        FileHandle.standardOutput.write(Data("PR12M 8 1214\n".utf8))
        received("5-probeA-historyBlocked-100",history:true)
        FileHandle.standardOutput.write(Data("PR12M 8 1215\n".utf8))
        ui.tap("history-replay-0",minSide:44)
        FileHandle.standardOutput.write(Data("PR12M 8 1216\n".utf8))
        received("6-probeA-historyBlocked-100",history:true)
        FileHandle.standardOutput.write(Data("PR12M 8 1217\n".utf8))
        ui.tap("panel-done")
        FileHandle.standardOutput.write(Data("PR12M 8 1218\n".utf8))
        ui.caption("钟表校准")
        FileHandle.standardOutput.write(Data("PR12M 8 1219\n".utf8))
        ui.tap("playback-rate",minSide:44)
        FileHandle.standardOutput.write(Data("PR12M 8 1220\n".utf8))
        ui.tap("replay",minSide:44)
        FileHandle.standardOutput.write(Data("PR12M 8 1221\n".utf8))
        received("7-probeB-pageBlocked-125")
        FileHandle.standardOutput.write(Data("PR12M 8 1222\n".utf8))
        ui.tap("automatic",minSide:44)
        FileHandle.standardOutput.write(Data("PR12M 8 1223\n".utf8))
        ui.find("choice-0",timeout:18)
        FileHandle.standardOutput.write(Data("PR12M 8 1224\n".utf8))
        ui.tap("choice-0")
        FileHandle.standardOutput.write(Data("PR12M 8 1225\n".utf8))
        ui.caption("北塔见日出")
        FileHandle.standardOutput.write(Data("PR12M 8 1226\n".utf8))
        received("8-probeB-auto-125")
        FileHandle.standardOutput.write(Data("PR12M 8 1227\n".utf8))
    }

    @MainActor
    func testDialogueLayoutHideRestoreAndReset() {
        continueAfterFailure=false
        FileHandle.standardOutput.write(Data("PR12M 9 1232\n".utf8))
        let ui=Screen()
        defer { ui.close() }
        // Both placements must act on the same live line. An inactive
        // subtitle or a hidden panel must not intercept taps.
        func selected(_ margin:Bool, file:StaticString = #filePath, line:UInt = #line) {
            let outside=ui.target("layout-margin",minSide:44,file:file,line:line)
            let overlay=ui.target("layout-overlay",minSide:44,file:file,line:line)
            XCTAssertEqual(outside.isSelected,margin,file:file,line:line)
            XCTAssertEqual(overlay.isSelected,!margin,file:file,line:line)
            XCTAssertTrue(outside.frame.intersection(overlay.frame).isEmpty,file:file,line:line)
        }
        FileHandle.standardOutput.write(Data("PR12M 9 1243\n".utf8))
        ui.tap("settings")
        FileHandle.standardOutput.write(Data("PR12M 9 1244\n".utf8))
        ui.tap("third-settings-page-1")
        FileHandle.standardOutput.write(Data("PR12M 9 1245\n".utf8))
        selected(true)
        FileHandle.standardOutput.write(Data("PR12M 9 1246\n".utf8))
        ui.tap("layout-overlay")
        FileHandle.standardOutput.write(Data("PR12M 9 1247\n".utf8))
        selected(false)
        FileHandle.standardOutput.write(Data("PR12M 9 1248\n".utf8))
        ui.tap("settings-revert")
        FileHandle.standardOutput.write(Data("PR12M 9 1249\n".utf8))
        ui.answer("cancel")
        FileHandle.standardOutput.write(Data("PR12M 9 1250\n".utf8))
        selected(false)
        FileHandle.standardOutput.write(Data("PR12M 9 1251\n".utf8))
        ui.tap("settings-revert")
        FileHandle.standardOutput.write(Data("PR12M 9 1252\n".utf8))
        ui.answer("confirm")
        FileHandle.standardOutput.write(Data("PR12M 9 1253\n".utf8))
        selected(true)
        FileHandle.standardOutput.write(Data("PR12M 9 1254\n".utf8))
        ui.tap("layout-overlay")
        FileHandle.standardOutput.write(Data("PR12M 9 1255\n".utf8))
        selected(false)
        FileHandle.standardOutput.write(Data("PR12M 9 1256\n".utf8))
        ui.tap("panel-done")
        FileHandle.standardOutput.write(Data("PR12M 9 1257\n".utf8))
        ui.absent("panel-done",context:"closed title settings")
        FileHandle.standardOutput.write(Data("PR12M 9 1258\n".utf8))
        ui.absent("layout-overlay",context:"closed title settings")
        FileHandle.standardOutput.write(Data("PR12M 9 1259\n".utf8))
        ui.start()
        FileHandle.standardOutput.write(Data("PR12M 9 1260\n".utf8))
        ui.tap("next-line")
        FileHandle.standardOutput.write(Data("PR12M 9 1261\n".utf8))
        ui.caption("钟表校准")
        FileHandle.standardOutput.write(Data("PR12M 9 1262\n".utf8))
        let plate=ui.target("history",minSide:44)
        let cover=plate.frame
        let surface=ui.find("scene-surface").frame
        FileHandle.standardOutput.write(Data("PR12M 9 1265\n".utf8))
        XCTAssertFalse(surface.isEmpty)
        FileHandle.standardOutput.write(Data("PR12M 9 1266\n".utf8))
        XCTAssertTrue(surface.intersection(cover).isEmpty,"Continue action covers the dialogue")
        FileHandle.standardOutput.write(Data("PR12M 9 1267\n".utf8))
        XCTAssertTrue(plate.label.contains("钟表校准"))
        FileHandle.standardOutput.write(Data("PR12M 9 1268\n".utf8))
        let toggle=ui.target("toggle-dialogue",minSide:44)
        let toggleFrame=toggle.frame
        FileHandle.standardOutput.write(Data("PR12M 9 1270\n".utf8))
        let exportFrame=ui.target("export-png",minSide:44).frame
        FileHandle.standardOutput.write(Data("PR12M 9 1271\n".utf8))
        ui.separate(["plate":cover,"toggle":toggle.frame,"export":exportFrame],in:ui.app.windows.firstMatch.frame)
        FileHandle.standardOutput.write(Data("PR12M 9 1272\n".utf8))
        XCTAssertTrue(toggle.frame.intersection(cover).isEmpty)
        FileHandle.standardOutput.write(Data("PR12M 9 1273\n".utf8))
        XCTAssertTrue(toggle.label.contains("隐字"))
        FileHandle.standardOutput.write(Data("PR12M 9 1274\n".utf8))
        toggle.tap()
        FileHandle.standardOutput.write(Data("PR12M 9 1275\n".utf8))
        ui.absent("history")
        FileHandle.standardOutput.write(Data("PR12M 9 1276\n".utf8))
        ui.absent("subtitle-text")
        FileHandle.standardOutput.write(Data("PR12M 9 1277\n".utf8))
        ui.target("reader-menu",minSide:44)
        FileHandle.standardOutput.write(Data("PR12M 9 1278\n".utf8))
        let restore=ui.target("toggle-dialogue",minSide:44)
        FileHandle.standardOutput.write(Data("PR12M 9 1279\n".utf8))
        XCTAssertEqual(restore.frame.midX,toggleFrame.midX,accuracy:1)
        FileHandle.standardOutput.write(Data("PR12M 9 1280\n".utf8))
        XCTAssertEqual(restore.frame.midY,toggleFrame.midY,accuracy:1)
        FileHandle.standardOutput.write(Data("PR12M 9 1281\n".utf8))
        XCTAssertEqual(ui.target("export-png",minSide:44).frame,exportFrame)
        FileHandle.standardOutput.write(Data("PR12M 9 1282\n".utf8))
        XCTAssertTrue(restore.label.contains("显字"))
        FileHandle.standardOutput.write(Data("PR12M 9 1283\n".utf8))
        restore.tap()
        FileHandle.standardOutput.write(Data("PR12M 9 1284\n".utf8))
        ui.caption("钟表校准")
        FileHandle.standardOutput.write(Data("PR12M 9 1285\n".utf8))
        ui.tap("history",minSide:44)
        FileHandle.standardOutput.write(Data("PR12M 9 1286\n".utf8))
        ui.find("current-transcript")
        FileHandle.standardOutput.write(Data("PR12M 9 1287\n".utf8))
        ui.tap("panel-done")
        FileHandle.standardOutput.write(Data("PR12M 9 1288\n".utf8))
        ui.caption("钟表校准")
        FileHandle.standardOutput.write(Data("PR12M 9 1289\n".utf8))
        ui.tap("reader-menu")
        FileHandle.standardOutput.write(Data("PR12M 9 1290\n".utf8))
        ui.tap("game-settings")
        FileHandle.standardOutput.write(Data("PR12M 9 1291\n".utf8))
        ui.tap("third-settings-page-1")
        FileHandle.standardOutput.write(Data("PR12M 9 1292\n".utf8))
        selected(false)
        FileHandle.standardOutput.write(Data("PR12M 9 1293\n".utf8))
        ui.tap("settings-reset")
        FileHandle.standardOutput.write(Data("PR12M 9 1294\n".utf8))
        ui.answer("confirm")
        FileHandle.standardOutput.write(Data("PR12M 9 1295\n".utf8))
        selected(true)
        FileHandle.standardOutput.write(Data("PR12M 9 1296\n".utf8))
        ui.tap("panel-done")
        FileHandle.standardOutput.write(Data("PR12M 9 1297\n".utf8))
        ui.checkMenu()
        FileHandle.standardOutput.write(Data("PR12M 9 1298\n".utf8))
        ui.continueFromMenu()
        FileHandle.standardOutput.write(Data("PR12M 9 1299\n".utf8))
        ui.caption("钟表校准")
        let key=ui.object("subtitle-text").exists ? "subtitle-text" : "history"
        FileHandle.standardOutput.write(Data("PR12M 9 1301\n".utf8))
        let outer=ui.target(key,minSide:44)
        FileHandle.standardOutput.write(Data("PR12M 9 1302\n".utf8))
        XCTAssertTrue(outer.label.contains("钟表校准"))
        // The phone's narrow strip and the tablet's bottom strip both
        // lie outside the old dialogue body even on rotated screen axes.
        FileHandle.standardOutput.write(Data("PR12M 9 1305\n".utf8))
        XCTAssertFalse(outer.frame.contains(CGPoint(x:cover.midX,y:cover.midY)))
        FileHandle.standardOutput.write(Data("PR12M 9 1306\n".utf8))
        outer.tap()
        FileHandle.standardOutput.write(Data("PR12M 9 1307\n".utf8))
        ui.find("current-transcript")
        FileHandle.standardOutput.write(Data("PR12M 9 1308\n".utf8))
        ui.tap("panel-done")
        FileHandle.standardOutput.write(Data("PR12M 9 1309\n".utf8))
        ui.caption("钟表校准")
        FileHandle.standardOutput.write(Data("PR12M 9 1310\n".utf8))
    }

    @MainActor
    func testTimingLevelsAndRestart() {
        continueAfterFailure=false
        FileHandle.standardOutput.write(Data("PR12M 10 1315\n".utf8))
        let ui=Screen()
        defer { ui.close() }
        var previousPreset:Int?
        func open() {
            previousPreset=nil
            ui.tap("settings")
            ui.tap("third-settings-page-1")
            XCTAssertTrue(ui.find("settings-tab-1").isSelected)
        }
        func number(_ field:String, _ level:Int, selected:Bool, tap:Bool=false,
                    file:StaticString = #filePath,line:UInt = #line) {
            let key="\(field)-interval-preset-\(level)"
            let rank=(field=="text" ? 0:10)+level
            let box="subtitle-controls"
            let began=ProcessInfo.processInfo.systemUptime
            var samples=0,drags=0,totalWaits=0
            defer { ui.record("preset",from:began,samples:samples,drags:drags,waits:totalWaits) }
            let cutoff=ProcessInfo.processInfo.systemUptime+45
            let pane=ui.find(box,file:file,line:line)
            let windows=ui.app.windows.containing(.any,identifier:box)
            guard windows.count==1 else {
                XCTFail("Expected one settings window for \(key)",file:file,line:line)
                return
            }
            let window=windows.element
            let screen=window.frame
            let viewport=pane.frame.intersection(screen)
            guard !screen.isEmpty,viewport.width>=44,viewport.height>=44 else {
                XCTFail("Unusable viewport for \(key) \(viewport)",file:file,line:line)
                return
            }
            let controls=ui.app.buttons.matching(identifier:key)
            var waits=0
            var observed=CGRect.zero
            var note="missing"
            while ProcessInfo.processInfo.systemUptime<cutoff {
                samples+=1
                let count=controls.count
                guard ProcessInfo.processInfo.systemUptime<cutoff else { note="deadline"; break }
                guard count<=1 else {
                    XCTFail("Duplicate preset \(key) count=\(count)",file:file,line:line)
                    return
                }
                let item=controls.firstMatch
                let frame=count==1 ? item.frame:.zero
                let onScreen = !frame.isEmpty && viewport.insetBy(dx:-1,dy:-1).contains(frame)
                if onScreen {
                    if min(frame.width,frame.height)+0.1<44 { note="undersized" }
                    else if !item.isEnabled { note="disabled" }
                    else if !item.isHittable { note="occluded" }
                    else if item.isSelected != selected { note="selection" }
                    else if tap && observed != frame { note="moving" }
                    else {
                        guard ProcessInfo.processInfo.systemUptime<cutoff else { note="deadline"; break }
                        previousPreset=rank
                        if tap { item.tap() }
                        return
                    }
                } else { note=frame.isEmpty ? "missing":"clipped" }
                // A final drag may materialize the lazy row one AX refresh later.
                // Never drag a genuinely occluded button out of view to force a hit.
                if onScreen || drags==12 {
                    guard waits<3,ProcessInfo.processInfo.systemUptime<cutoff else { break }
                    waits+=1
                    totalWaits+=1
                    observed=note=="moving" ? frame:.zero
                    ui.settle(0.15)
                    continue
                }
                // Text levels precede automatic levels. An absent lazy child
                // has no useful frame when returning to the earlier grid.
                let earlier=frame.isEmpty ? rank < (previousPreset ?? 0):frame.midY<viewport.midY
                let bounds=viewport.intersection(screen.insetBy(dx:8,dy:18))
                guard bounds.width>=44,bounds.height>=44,ProcessInfo.processInfo.systemUptime<cutoff else { break }
                let x=(bounds.minX+min(35,bounds.width*0.16)-screen.minX)/screen.width
                let top=(bounds.minY+bounds.height*0.21-screen.minY)/screen.height
                let bottom=(bounds.maxY-bounds.height*0.21-screen.minY)/screen.height
                let start=window.coordinate(withNormalizedOffset:CGVector(dx:x,dy:earlier ? top:bottom))
                let end=window.coordinate(withNormalizedOffset:CGVector(dx:x,dy:earlier ? bottom:top))
                start.press(forDuration:0.08,thenDragTo:end,withVelocity:.slow,thenHoldForDuration:0.15)
                drags+=1
                waits=0
                observed = .zero
                ui.settle(0.1)
            }
            XCTFail("Numbered control unreachable \(key) state=\(note) drags=\(drags) waits=\(waits) viewport=\(viewport)",file:file,line:line)
        }
        FileHandle.standardOutput.write(Data("PR12M 10 1402\n".utf8))
        open()
        FileHandle.standardOutput.write(Data("PR12M 10 1403\n".utf8))
        for field in ["text","auto"] {
            FileHandle.standardOutput.write(Data("PR12M 10 1404\n".utf8))
            number(field,7,selected:true)
            FileHandle.standardOutput.write(Data("PR12M 10 1405\n".utf8))
            number(field,10,selected:false,tap:true)
            FileHandle.standardOutput.write(Data("PR12M 10 1406\n".utf8))
            number(field,10,selected:true)
            FileHandle.standardOutput.write(Data("PR12M 10 1407\n".utf8))
            number(field,7,selected:false)
        }
        FileHandle.standardOutput.write(Data("PR12M 10 1409\n".utf8))
        ui.tap("panel-done")
        ui.target("start")
        ui.settle(0.6)
        FileHandle.standardOutput.write(Data("PR12M 10 1412\n".utf8))
        ReaderLaunch.background(ui.app,scenario:ui.scenario)
        FileHandle.standardOutput.write(Data("PR12M 10 1413\n".utf8))
        ui.close()
        FileHandle.standardOutput.write(Data("PR12M 10 1414\n".utf8))
        ui.launch()
        FileHandle.standardOutput.write(Data("PR12M 10 1415\n".utf8))
        open()
        FileHandle.standardOutput.write(Data("PR12M 10 1416\n".utf8))
        number("text",10,selected:true)
        FileHandle.standardOutput.write(Data("PR12M 10 1417\n".utf8))
        number("auto",10,selected:true)
        // The automatic timer and text clock occupy independent profile keys.
        FileHandle.standardOutput.write(Data("PR12M 10 1419\n".utf8))
        number("auto",7,selected:false,tap:true)
        FileHandle.standardOutput.write(Data("PR12M 10 1420\n".utf8))
        number("auto",7,selected:true)
        FileHandle.standardOutput.write(Data("PR12M 10 1421\n".utf8))
        number("text",10,selected:true)
        FileHandle.standardOutput.write(Data("PR12M 10 1422\n".utf8))
        ui.tap("settings-reset")
        FileHandle.standardOutput.write(Data("PR12M 10 1423\n".utf8))
        ui.answer("confirm")
        FileHandle.standardOutput.write(Data("PR12M 10 1424\n".utf8))
        number("text",7,selected:true)
        FileHandle.standardOutput.write(Data("PR12M 10 1425\n".utf8))
        number("auto",7,selected:true)
        FileHandle.standardOutput.write(Data("PR12M 10 1426\n".utf8))
        ui.tap("panel-done")
        FileHandle.standardOutput.write(Data("PR12M 10 1427\n".utf8))
        ui.target("start")
        FileHandle.standardOutput.write(Data("PR12M 10 1428\n".utf8))
    }

    @MainActor
    func testSettingsOptionsPersistAndFeedPreview() {
        continueAfterFailure=false
        FileHandle.standardOutput.write(Data("PR12M 11 1433\n".utf8))
        let ui=Screen()
        defer { ui.close() }
        let captions="subtitle-controls", touch="touch-controls", confirm="confirmation-controls"
        func open() {
            ui.tap("settings")
            ui.tap("third-settings-page-1",minSide:44)
            XCTAssertTrue(ui.find("settings-tab-1").isSelected)
            XCTAssertFalse(ui.find("settings-revert").isEnabled)
        }
        func row(_ key:String, in group:String, file:StaticString = #filePath,line:UInt = #line) -> XCUIElement {
            let began=ProcessInfo.processInfo.systemUptime
            var samples=0,drags=0
            defer { ui.record("row",from:began,samples:samples,drags:drags) }
            let pane=ui.find(group,file:file,line:line)
            let bounds=pane.frame.intersection(ui.app.windows.firstMatch.frame)
            let clip=bounds.insetBy(dx:-1,dy:-1)
            for attempt in 0...9 {
                samples+=1
                let target=ui.object(key)
                let present=target.exists
                let rect=present ? target.frame:.zero
                if present && !rect.isEmpty && clip.contains(rect) {
                    // A visible but blocked row must fail the real target check.
                    // Keep the fresh hit, enabled and 44-point checks before use.
                    return ui.target(key,minSide:44,file:file,line:line) { verified in
                        XCTAssertTrue(clip.contains(verified),"Setting shifted \(key) in \(group)",file:file,line:line)
                    }
                }
                guard attempt<9 else { break }
                let higher=present && !rect.isEmpty && rect.midY<bounds.midY
                // Drag the leading margin, not a slider thumb.
                let start=pane.coordinate(withNormalizedOffset:CGVector(dx:0.08,dy:higher ? 0.26:0.74))
                let end=pane.coordinate(withNormalizedOffset:CGVector(dx:0.08,dy:higher ? 0.74:0.26))
                start.press(forDuration:0.08,thenDragTo:end,withVelocity:.slow,thenHoldForDuration:0.12)
                drags+=1
            }
            XCTFail("Unreachable setting \(key) in \(group)",file:file,line:line)
            return ui.object(key)
        }
        func change(_ key:String, in group:String) -> Bool {
            let target=row(key,in:group)
            let before=target.isSelected
            target.tap()
            XCTAssertEqual(ui.find(key).isSelected,!before,key)
            return !before
        }
        func checkPair() {
            XCTAssertEqual(ui.find("settings-preview-primary").label,"清晨到站。")
            XCTAssertEqual(ui.find("settings-preview-secondary").label,"早朝、駅に着いた。")
        }
        func prompts() {
            ui.tap("third-settings-page-2",minSide:44)
            ui.tap("settings-tab-6",minSide:44)
        }
        FileHandle.standardOutput.write(Data("PR12M 11 1487\n".utf8))
        open()
        FileHandle.standardOutput.write(Data("PR12M 11 1488\n".utf8))
        ui.absent("settings-preview-secondary")
        FileHandle.standardOutput.write(Data("PR12M 11 1489\n".utf8))
        row("settings-language-ja",in:captions).tap()
        FileHandle.standardOutput.write(Data("PR12M 11 1490\n".utf8))
        XCTAssertEqual(ui.find("settings-preview-primary").label,"早朝、駅に着いた。")
        FileHandle.standardOutput.write(Data("PR12M 11 1491\n".utf8))
        row("settings-language-both",in:captions).tap()
        FileHandle.standardOutput.write(Data("PR12M 11 1492\n".utf8))
        checkPair()
        FileHandle.standardOutput.write(Data("PR12M 11 1493\n".utf8))
        row("font-rounded",in:captions).tap()
        FileHandle.standardOutput.write(Data("PR12M 11 1494\n".utf8))
        XCTAssertTrue(ui.find("font-rounded").isSelected)
        FileHandle.standardOutput.write(Data("PR12M 11 1495\n".utf8))
        let bold=change("setting-option-bold",in:captions)
        FileHandle.standardOutput.write(Data("PR12M 11 1496\n".utf8))
        checkPair()
        FileHandle.standardOutput.write(Data("PR12M 11 1497\n".utf8))
        ui.tap("settings-tab-2",minSide:44)
        FileHandle.standardOutput.write(Data("PR12M 11 1498\n".utf8))
        let swipe=change("setting-option-swipes",in:touch)
        FileHandle.standardOutput.write(Data("PR12M 11 1499\n".utf8))
        let choice=change("setting-option-resumeAutomatic",in:touch)
        FileHandle.standardOutput.write(Data("PR12M 11 1500\n".utf8))
        ui.tap("settings-tab-4",minSide:44)
        FileHandle.standardOutput.write(Data("PR12M 11 1501\n".utf8))
        let motion=change("setting-option-reducedMotion",in:"visual-controls")
        FileHandle.standardOutput.write(Data("PR12M 11 1502\n".utf8))
        prompts()
        FileHandle.standardOutput.write(Data("PR12M 11 1503\n".utf8))
        XCTAssertTrue(row("confirm-option-save",in:confirm).isSelected)
        FileHandle.standardOutput.write(Data("PR12M 11 1504\n".utf8))
        XCTAssertFalse(change("setting-option-quickSave",in:confirm))
        FileHandle.standardOutput.write(Data("PR12M 11 1505\n".utf8))
        XCTAssertTrue(row("confirm-option-save",in:confirm).isSelected)
        FileHandle.standardOutput.write(Data("PR12M 11 1506\n".utf8))
        ui.tap("panel-done")
        FileHandle.standardOutput.write(Data("PR12M 11 1507\n".utf8))
        ui.target("start")
        FileHandle.standardOutput.write(Data("PR12M 11 1508\n".utf8))
        ReaderLaunch.background(ui.app,scenario:ui.scenario)
        FileHandle.standardOutput.write(Data("PR12M 11 1509\n".utf8))
        ui.close()
        FileHandle.standardOutput.write(Data("PR12M 11 1510\n".utf8))
        ui.launch(phase:"settings option readback")
        FileHandle.standardOutput.write(Data("PR12M 11 1511\n".utf8))
        open()
        FileHandle.standardOutput.write(Data("PR12M 11 1512\n".utf8))
        checkPair()
        FileHandle.standardOutput.write(Data("PR12M 11 1513\n".utf8))
        XCTAssertTrue(row("settings-language-both",in:captions).isSelected)
        FileHandle.standardOutput.write(Data("PR12M 11 1514\n".utf8))
        XCTAssertTrue(row("font-rounded",in:captions).isSelected)
        FileHandle.standardOutput.write(Data("PR12M 11 1515\n".utf8))
        XCTAssertEqual(row("setting-option-bold",in:captions).isSelected,bold)
        FileHandle.standardOutput.write(Data("PR12M 11 1516\n".utf8))
        ui.tap("settings-tab-2",minSide:44)
        FileHandle.standardOutput.write(Data("PR12M 11 1517\n".utf8))
        XCTAssertEqual(row("setting-option-swipes",in:touch).isSelected,swipe)
        FileHandle.standardOutput.write(Data("PR12M 11 1518\n".utf8))
        XCTAssertEqual(row("setting-option-resumeAutomatic",in:touch).isSelected,choice)
        FileHandle.standardOutput.write(Data("PR12M 11 1519\n".utf8))
        ui.tap("settings-tab-4",minSide:44)
        FileHandle.standardOutput.write(Data("PR12M 11 1520\n".utf8))
        XCTAssertEqual(row("setting-option-reducedMotion",in:"visual-controls").isSelected,motion)
        FileHandle.standardOutput.write(Data("PR12M 11 1521\n".utf8))
        prompts()
        FileHandle.standardOutput.write(Data("PR12M 11 1522\n".utf8))
        XCTAssertTrue(row("confirm-option-save",in:confirm).isSelected)
        FileHandle.standardOutput.write(Data("PR12M 11 1523\n".utf8))
        XCTAssertFalse(row("setting-option-quickSave",in:confirm).isSelected)
        FileHandle.standardOutput.write(Data("PR12M 11 1524\n".utf8))
        ui.tap("settings-reset")
        FileHandle.standardOutput.write(Data("PR12M 11 1525\n".utf8))
        ui.answer("confirm")
        FileHandle.standardOutput.write(Data("PR12M 11 1526\n".utf8))
        XCTAssertTrue(row("setting-option-quickSave",in:confirm).isSelected)
        FileHandle.standardOutput.write(Data("PR12M 11 1527\n".utf8))
        ui.tap("third-settings-page-1",minSide:44)
        FileHandle.standardOutput.write(Data("PR12M 11 1528\n".utf8))
        XCTAssertTrue(row("settings-language-zh",in:captions).isSelected)
        FileHandle.standardOutput.write(Data("PR12M 11 1529\n".utf8))
        ui.absent("settings-preview-secondary")
        FileHandle.standardOutput.write(Data("PR12M 11 1530\n".utf8))
        ui.tap("panel-done")
        FileHandle.standardOutput.write(Data("PR12M 11 1531\n".utf8))
        ui.target("start")
        FileHandle.standardOutput.write(Data("PR12M 11 1532\n".utf8))
    }
}

// In the two neutral XCUI runners only. Never synthesize a tap.
@MainActor
private enum TitleGate {
    static func resolve(_ app:XCUIApplication, key:String, until deadline:Date) -> XCUIElement? {
        var previous:CGRect?
        while Date() < deadline {
            // Avoid retaining the first launch AX node across a replacement.
            let buttons=app.buttons.matching(identifier:key)
            var current:CGRect?
            if app.state == .runningForeground && buttons.count == 1 {
                let item=buttons.element
                if item.exists && item.isEnabled && item.isHittable {
                    let frame=item.frame
                    if !frame.isEmpty {
                        if previous == frame && Date() < deadline { return item }
                        current=frame
                    }
                }
            }
            previous=current
            RunLoop.current.run(until:min(deadline,Date().addingTimeInterval(0.12)))
        }
        return nil
    }

    static func status(_ app:XCUIApplication, key:String) -> String {
        // Order: start, load, settings, chapters, exit, manage, show-guide.
        // x = no AX hit, d = disabled, ! = duplicate, - = absent.
        let ids=["start","load","settings","chapters","exit","manage","show-guide"]
        let bank=ids.map { id -> String in
            let query=app.buttons.matching(identifier:id)
            let count=query.count
            if count == 0 { return "-" }
            if count > 1 { return "!" }
            let button=query.element
            if !button.exists { return "?" }
            if !button.isEnabled { return "d" }
            return button.isHittable ? "+" : "x"
        }.joined()
        let matches=app.descendants(matching:.any).matching(identifier:key)
        let node=matches.firstMatch
        let type=node.exists ? node.elementType.rawValue : 0
        let frame=node.exists ? node.frame : .zero
        let window=app.windows.firstMatch
        let visible=window.exists && window.isHittable
        let size=window.exists ? window.frame.size : .zero
        return "bank=\(bank) matches=\(matches.count) type=\(type) windows=\(app.windows.count) winHit=\(visible) state=\(app.state.rawValue) angle=\(XCUIDevice.shared.orientation.rawValue) alerts=\(app.alerts.count) progress=\(app.progressIndicators.count) keyboard=\(app.keyboards.count) sheets=\(app.sheets.count) frame=\(frame) size=\(size)"
    }
}
