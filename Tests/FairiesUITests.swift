import XCTest
import UIKit

final class FairiesUITests:XCTestCase {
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
        XCTAssertEqual(output,"tone-v1 silent=1 live=9 auto=3 replay=4 handoff=1 pitch=5 duration=5")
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
        XCTAssertEqual(values["metalPixels"] as? Int,metal == "pass" ? 257*149*9 : 0)
        let count = try XCTUnwrap(values["scaledModes"] as? Int)
        let reason = try XCTUnwrap(values["reason"] as? String)
        XCTAssertTrue(scaler=="pass" ? count>0 && reason.isEmpty : !reason.isEmpty)
        print("SIGNAL-RESULT canvas-v1 png=pass cases=9 metal=\(metal) metalFX=\(scaler) modes=\(count) reason=\(reason)")
    }
}
