import XCTest
import UIKit

final class FairiesUITests:XCTestCase {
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

    private enum Example { case audio, canvas, film }

    @MainActor
    private func measureSignal(_ example:Example) throws -> String {
        continueAfterFailure = false
        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"] = UUID().uuidString
        // Do not force the counter off in the argument domain. It has priority
        // over the isolated defaults suite used by the canvas visibility test.
        let arguments:[String]
        switch example {
        case .audio: arguments=["-ToneProbe","-VoiceProof"]
        case .canvas: arguments=["-PixelProbe"]
        case .film: arguments=["-FilmProbe"]
        }
        app.launchArguments = ["-SpeechLocalMandarin","NO"] + arguments
        XCTAssertFalse(app.launchArguments.contains("-RendererFrameCounter"))
        app.launch()
        defer { app.terminate() }
        let output = app.staticTexts["signal-complete"]
        XCTAssertTrue(output.waitForExistence(timeout:160),"signal probe did not finish, state \(app.state.rawValue)")
        let value = output.label
        XCTAssertFalse(value.hasPrefix("failed"),"probe \(value)")
        return value
    }

    @MainActor
    func testAutomaticPlaybackAndPitch() throws {
        let output = try measureSignal(.audio)
        XCTAssertEqual(output,"tone-v2 silent=1 live=11 auto=5 replay=4 handoff=1 pitch=5 duration=5 pairs=2")
        print("SIGNAL-RESULT \(output)")
    }

    @MainActor
    func testFilmMomentAndPNG() throws {
        let output = try measureSignal(.film)
        XCTAssertEqual(output,"film-v1 canvas=160x96 pts=24 plain=24 overlay=4 reject=2 clock=pass owner=pass roots=pass")
        print("SIGNAL-RESULT \(output)")
    }

    @MainActor
    func testOriginalCanvasAndPNG() throws {
        let output = try measureSignal(.canvas)
        let values = try XCTUnwrap(try JSONSerialization.jsonObject(with:Data(output.utf8)) as? [String:Any])
        XCTAssertEqual(values["status"] as? String,"pass")
        XCTAssertEqual(values["png"] as? String,"pass")
        let metal = try XCTUnwrap(values["metal"] as? String)
        let scaler = try XCTUnwrap(values["metalFX"] as? String)
        XCTAssertTrue(["pass","skip"].contains(metal) && ["pass","skip"].contains(scaler))
        XCTAssertTrue(metal == "pass" || scaler == "skip")
        XCTAssertEqual(values["canvas"] as? String,"257x149")
        XCTAssertEqual(values["pngCases"] as? Int,9)
        XCTAssertEqual(values["pngPixels"] as? Int,257*149*9)
        XCTAssertEqual(values["rootRestore"] as? Bool,true)
        XCTAssertEqual(values["pngIdentity"] as? Bool,true)
        XCTAssertEqual(values["invalidRejected"] as? Int,2)
        XCTAssertEqual(values["hud"] as? String,metal)
        XCTAssertEqual(values["filterSamples"] as? Int,metal == "pass" ? 96:0)
        XCTAssertEqual(values["metalPixels"] as? Int,metal == "pass" ? 257*149*9 : 0)
        let count = try XCTUnwrap(values["scaledModes"] as? Int)
        let reason = try XCTUnwrap(values["reason"] as? String)
        XCTAssertTrue(scaler=="pass" ? count>0 && reason.isEmpty : !reason.isEmpty)
        print("SIGNAL-RESULT canvas-v1 png=pass cases=9 metal=\(metal) metalFX=\(scaler) modes=\(count) reason=\(reason)")
    }

    // Exercise real UIKit/SwiftUI hit targets and the independently metered
    // speech bus together. Every call must advance the player's receipt index.
    @MainActor
    func testReaderTapAndMeasuredVoice() {
        readAndMeasure(stereo:false)
    }

    @MainActor
    func testStereoScoreAndVoice() {
        readAndMeasure(stereo:true)
    }

    @MainActor
    private func readAndMeasure(stereo:Bool) {
        continueAfterFailure = false
        let app = XCUIApplication()
        // An iPad can carry the probe window's orientation into the reader.
        // Establish a fresh landscape transition only while the app is stopped.
        if UIDevice.current.userInterfaceIdiom == .pad {
            if app.state != .notRunning { app.terminate() }
            guard app.wait(for:.notRunning,timeout:10) else {
                XCTFail("Previous iPad probe still running")
                return
            }
            if XCUIDevice.shared.orientation == .landscapeLeft {
                XCUIDevice.shared.orientation = .portrait
                RunLoop.current.run(until:Date().addingTimeInterval(0.9))
            }
        }
        if XCUIDevice.shared.orientation != .landscapeLeft {
            XCUIDevice.shared.orientation = .landscapeLeft
            RunLoop.current.run(until:Date().addingTimeInterval(0.9))
        }
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"] = UUID().uuidString
        app.launchArguments = ["-SpeechLocalMandarin","NO","-ToneProbe","-VoiceProof","-ReadTones",
                               "-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
        if stereo { app.launchArguments.append("-StereoCheck") }
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.wait(for:.runningForeground,timeout:35))
        func control(_ key:String) -> XCUIElement {
            app.descendants(matching:.any).matching(identifier:key).firstMatch
        }
        func state() -> String {
            let first=app.windows.firstMatch
            let frame=first.exists ? first.frame : .zero
            let ids=["signal-running","signal-complete","start","settings","title-settings","next-line","panel-done"]
            let visible=ids.filter { control($0).exists }.joined(separator:",")
            return "state=\(app.state.rawValue) window=\(frame) angle=\(XCUIDevice.shared.orientation.rawValue) alerts=\(app.alerts.count) elements=\(visible)"
        }
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout:10),state())
        func tap(_ key:String, minimum:CGFloat=0, file:StaticString = #filePath, line:UInt = #line) {
            var button=control(key)
            guard button.waitForExistence(timeout:key == "start" ? 50 : 14) else {
                XCTFail("Missing \(key) \(state())",file:file,line:line)
                return
            }
            let end=Date().addingTimeInterval(7)
            if key == "start" {
                guard let fresh=TitleGate.resolve(app,key:key,until:end) else {
                    XCTFail("Blocked \(key) \(TitleGate.status(app,key:key)) \(state())",file:file,line:line)
                    return
                }
                button=fresh
            } else {
                while !button.isHittable && Date() < end {
                    RunLoop.current.run(until:Date().addingTimeInterval(0.12))
                }
            }
            guard button.isEnabled && button.isHittable else {
                XCTFail("Blocked \(key) enabled=\(button.isEnabled) hit=\(button.isHittable) \(button.frame) \(state())",file:file,line:line)
                return
            }
            let box=button.frame
            XCTAssertGreaterThanOrEqual(min(box.height,box.width)+0.1,minimum,key,file:file,line:line)
            button.tap()
        }
        func meter(_ ordinal:Int, _ clip:String, history:Bool=false, fast:Bool=false,
                   file:StaticString = #filePath, line:UInt = #line) {
            let key=history ? "history-feedback" : "playback-rate"
            let mark="#\(ordinal) "+clip+(fast ? "@125:music:pitch" : "@100:music:")
            let request=NSPredicate(format:"identifier == %@ AND value CONTAINS %@",key,mark)
            // Poll just the live button or the transcript header. A history
            // list can have dozens of independently changing AX descendants.
            let controls=history ? app.staticTexts : app.buttons
            let item=controls.matching(request).firstMatch
            if !item.waitForExistence(timeout:16) {
                let current=controls.matching(identifier:key).firstMatch
                let observed=current.exists ? (current.value as? String ?? "no-value"):"not-mounted"
                XCTFail("Meter \(mark) on \(key) observed \(observed.suffix(128))",file:file,line:line)
            }
        }
        XCTAssertFalse(control("signal-complete").exists || control("signal-running").exists,state())
        tap("start")
        // Input zero is a silent AAC track over a nonzero backing track.
        // It must never consume a live voice receipt.
        tap("next-line")
        meter(1,"ja-one")
        tap("replay",minimum:44)
        meter(2,"ja-one")
        tap("next-line")
        meter(3,"zh-two")
        tap("history",minimum:44)
        tap("history-replay-current",minimum:44)
        meter(4,"zh-two",history:true)
        tap("history-replay-current",minimum:44)
        meter(5,"zh-two",history:true)
        tap("history-line-1",minimum:44)
        meter(6,"ja-one",history:true)
        tap("history-replay-1",minimum:44)
        meter(7,"ja-one",history:true)
        tap("panel-done")
        // Exiting a preview must leave the cursor on the second audible
        // line. Automatic playback should resume there and stop at a choice.
        tap("playback-rate",minimum:44)
        tap("automatic",minimum:44)
        let choice=control("choice-0")
        XCTAssertTrue(choice.waitForExistence(timeout:45))
        tap("choice-0")
        meter(8,"zh-two",fast:true)
        meter(9,"ja-three",fast:true)
        let trail=app.buttons.matching(identifier:"playback-rate").firstMatch.value as? String ?? ""
        XCTAssertEqual(trail.filter { $0 == "#" }.count,9,"Duplicate or missing speech")
        if stereo {
            XCTAssertEqual(trail.components(separatedBy:":score-lr").count-1,9,"Missing independent music meter")
            print("SIGNAL-RESULT stereo-v1 score=alac24x2@44100 voice=aac@48000 transition=2to1 musicLR=9 speech=9 auto=2")
        } else {
            XCTAssertFalse(trail.contains(":score-lr"))
            print("SIGNAL-RESULT reader-v1 replay=5 live=9 history=4 auto=2 rate=125")
        }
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
