#if os(iOS) && targetEnvironment(simulator)
import XCTest
import UIKit
import Foundation

final class FairiesUITests: XCTestCase {
    override func setUp() {
        super.setUp()
        addTeardownBlock {
            await MainActor.run {
                let app=XCUIApplication()
                guard app.state != .notRunning else { return }
                app.terminate()
                XCTAssertTrue(app.wait(for:.notRunning,timeout:10))
            }
        }
    }
    @MainActor private var beforeOrientation:UIDeviceOrientation = .unknown
    @MainActor private func existing(_ token:String) throws -> XCUIApplication {
        continueAfterFailure=false
        let a=XCUIApplication()
        beforeOrientation=XCUIDevice.shared.orientation
        if a.state != .notRunning { a.terminate() }
        XCTAssertTrue(a.wait(for:.notRunning,timeout:10))
        if UIDevice.current.userInterfaceIdiom == .pad && beforeOrientation == .landscapeLeft {
            XCUIDevice.shared.orientation = .portrait
            RunLoop.current.run(until:Date().addingTimeInterval(0.9))
        }
        if XCUIDevice.shared.orientation != .landscapeLeft {
            XCUIDevice.shared.orientation = .landscapeLeft
            RunLoop.current.run(until:Date().addingTimeInterval(0.8))
        }
        let profile=UUID().uuidString
        a.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"]=profile
        a.launchArguments=["-SessionCheck","-VoiceProof","-NeutralAudio8","-AppleLanguages","(zh-Hans)",
                           "-AppleLocale","zh_CN","-SpeechLocalMandarin","NO","-RendererFrameCounter","NO"]
        if token=="narrator" { a.launchArguments.append("-NeutralNarrator8") }
        print("AUDIO8 opening "+token)
        a.launch()
        XCTAssertTrue(a.wait(for:.runningForeground,timeout:32),token)
        let menu=token=="library" ? "chapters":"settings"
        let window=a.windows.containing(.button,identifier:menu).firstMatch
        XCTAssertTrue(a.buttons.matching(identifier:menu).firstMatch.waitForExistence(timeout:45),token)
        XCTAssertTrue(window.waitForExistence(timeout:18),token)
        XCTAssertGreaterThan(window.frame.width,window.frame.height,token)
        openTitle(a,menu)
        if token=="library" { tap(a,"music") }
        else {
            XCTAssertTrue(el(a,"settings-tab-0").waitForExistence(timeout:9),token)
            if ["role","pitchzh","pitchja","narrator"].contains(token) {
                tap(a,"settings-tab-3")
                XCTAssertTrue(el(a,"settings-tab-3").isSelected,token)
                let probe=token=="narrator" ? "narration-ja":"tuning-reference"
                XCTAssertTrue(el(a,probe).waitForExistence(timeout:8),probe)
            } else {
                XCTAssertTrue(el(a,"settings-tab-0").isSelected,token)
            }
        }
        print("AUDIO8 reached "+token)
        return a
    }
    @MainActor private func finish(_ a:XCUIApplication) {
        a.terminate()
        XCTAssertTrue(a.wait(for:.notRunning,timeout:12))
        if beforeOrientation != .unknown && beforeOrientation != XCUIDevice.shared.orientation {
            XCUIDevice.shared.orientation=beforeOrientation
        }
    }
    @MainActor private func el(_ a:XCUIApplication,_ id:String)->XCUIElement {
        a.descendants(matching:.any).matching(identifier:id).firstMatch
    }
    @MainActor private func openTitle(_ a:XCUIApplication,_ id:String) {
        // Startup can replace the original accessibility node. Wait for two
        // stable observations of a single enabled button before the sole tap.
        let limit=Date().addingTimeInterval(36)
        var last:CGRect?
        let window=a.windows.containing(.button,identifier:id).firstMatch
        repeat {
            let buttons=a.buttons.matching(identifier:id)
            var frame:CGRect?
            if a.state == .runningForeground && buttons.count==1 {
                let item=buttons.element
                if item.exists && item.isEnabled && item.isHittable && !item.frame.isEmpty &&
                    window.exists && window.frame.contains(item.frame) {
                    frame=item.frame
                    if frame==last { item.tap(); return }
                }
            }
            last=frame
            RunLoop.current.run(until:Date().addingTimeInterval(0.12))
        } while Date()<limit
        XCTFail("Title unavailable "+id)
    }
    @MainActor private func reveal(_ a:XCUIApplication,_ id:String) {
        let e=el(a,id)
        let tuning=id.hasPrefix("tuning-") || id.hasPrefix("narration-")
        let audio=id.hasPrefix("setting") && !id.hasPrefix("settings-tab-")
            || id.hasPrefix("live-voice-") || id=="voice-preview"
        guard tuning || audio else { return }
        let owner=a.scrollViews.containing(.any,identifier:id).firstMatch
        let frame=a.frame
        for _ in 0..<9 {
            if e.exists && e.isHittable && (!owner.exists ||
                owner.frame.insetBy(dx:0,dy:-1).contains(e.frame)) { return }
            // Move only the scroll view that owns the control. In particular,
            // never drag the system volume slider or a game volume thumb.
            let view:XCUIElement
            if owner.exists { view=owner }
            else {
                let panes=a.scrollViews.allElementsBoundByIndex.filter {
                    $0.frame.height>frame.height*0.28 && $0.frame.width>frame.width*0.26
                }
                guard let part=panes.first(where:{ ($0.frame.midX>frame.midX)==tuning }) else { return }
                view=part
            }
            let top=["settings-music","settings-music-min","settings-music-max",
                     "settings-preview-effect","settings-preview-music","tuning-reference",
                     "tuning-gain","narration-ja","narration-zh","narration-off","narration-follow"]
            let down=e.exists && !e.frame.isEmpty ? e.frame.midY>view.frame.midY : !top.contains(id)
            let system=el(a,"system-volume-slider")
            guard let path=AudioScale.scroll(view.frame,in:frame,advance:down,
                                             avoid:system.exists ? system.frame:.null) else {
                XCTFail("Unsafe audio pane")
                return
            }
            let start=a.coordinate(withNormalizedOffset:CGVector(dx:path.start.x,dy:path.start.y))
            let end=a.coordinate(withNormalizedOffset:CGVector(dx:path.end.x,dy:path.end.y))
            start.press(forDuration:0.05,thenDragTo:end,withVelocity:.slow,thenHoldForDuration:0.15)
        }
    }
    @MainActor private func ready(_ a:XCUIApplication,_ id:String)->XCUIElement {
        let e=el(a,id)
        if !e.exists { _=e.waitForExistence(timeout:1) }
        reveal(a,id)
        let limit=Date().addingTimeInterval(12)
        repeat {
            if e.exists && e.isEnabled && e.isHittable && !e.frame.isEmpty {
                XCTAssertEqual(a.descendants(matching:.any).matching(identifier:id).count,1,id)
                return e
            }
            RunLoop.current.run(until:Date().addingTimeInterval(0.12))
        } while Date()<limit
        XCTFail("Not ready \(id) exists=\(e.exists) frame=\(e.exists ? e.frame : .zero)")
        return e
    }
    @MainActor private func level(_ a:XCUIApplication,_ slider:XCUIElement,_ id:String)->CGFloat? {
        // Voice reference headers are themselves buttons. Their accessibility
        // value can switch from the percent to a playback receipt mid-drag.
        let separate=id=="settings-播放倍速" || id.hasPrefix("tuning-pitch-")
        let readout=separate ? el(a,id+"-value").label : (slider.value as? String ?? "")
        return AudioScale.position(readout,id:id)
    }
    @MainActor private func drag(_ a:XCUIApplication,_ slider:XCUIElement,_ id:String,_ target:CGFloat) {
        guard slider.exists,slider.isHittable,slider.isEnabled,slider.elementType == .slider,
              slider.identifier==id,id != "system-volume-slider",a.frame.contains(slider.frame),
              let before=level(a,slider,id),
              let x=Motion9.thumb(before,width:slider.frame.width),
              let y=Motion9.thumb(target,width:slider.frame.width) else {
            XCTFail("Unreadable slider "+id)
            return
        }
        let start=slider.coordinate(withNormalizedOffset:CGVector(dx:x,dy:0.5))
        let end=slider.coordinate(withNormalizedOffset:CGVector(dx:y,dy:0.5))
        let output=el(a,"system-volume-slider")
        if output.exists && output.frame.intersects(slider.frame) {
            XCTFail("Blocked output volume overlap")
            return
        }
        start.press(forDuration:0.12,thenDragTo:end,withVelocity:.slow,thenHoldForDuration:0.20)
        let deadline=Date().addingTimeInterval(8)
        repeat {
            if let value=level(a,slider,id),abs(value-target)<=0.12,
               target>before ? value>before : value<before { return }
            RunLoop.current.run(until:Date().addingTimeInterval(0.12))
        } while Date()<deadline
        XCTFail("Slider failed to move "+id+" to "+String(Double(target)))
    }
    @MainActor private func tap(_ a:XCUIApplication,_ id:String) {
        print("AUDIO8 tap "+id)
        ready(a,id).tap()
        if id.hasPrefix("narration-") {
            let limit=Date().addingTimeInterval(4)
            repeat {
                if el(a,id).isSelected { break }
                RunLoop.current.run(until:Date().addingTimeInterval(0.1))
            } while Date()<limit
            for key in ["narration-ja","narration-zh","narration-off","narration-follow"] {
                let choice=el(a,key)
                XCTAssertTrue(choice.exists,key)
                XCTAssertEqual(choice.isSelected,key==id,key)
            }
        }
    }

    @MainActor private func wait(_ a: XCUIApplication,_ id:String,_ condition:String,_ value:String) {
        reveal(a,id)
        let e=el(a,id)
        let p=XCTNSPredicateExpectation(predicate:NSPredicate(format:condition,value),object:e)
        XCTAssertEqual(XCTWaiter.wait(for:[p],timeout:5),.completed,id)
    }
    @MainActor private func enabled(_ a: XCUIApplication,_ id:String,_ value:Bool) {
        let e=el(a,id)
        XCTAssertTrue(e.waitForExistence(timeout:4))
        let p=XCTNSPredicateExpectation(predicate:NSPredicate(format:"enabled == %@",NSNumber(value:value)),object:e)
        XCTAssertEqual(XCTWaiter.wait(for:[p],timeout:4),.completed,id)
    }
    @MainActor private func adjust(_ a:XCUIApplication,_ id:String) {
        let slider=ready(a,id)
        XCTAssertEqual(slider.elementType,.slider)
        let before=slider.value as? String
        guard let initial=level(a,slider,id) else { XCTFail("Unknown unit "+id); return }
        if initial<0.40 { drag(a,slider,id,0.84) }
        drag(a,slider,id,0.26)
        let low=slider.value as? String
        drag(a,slider,id,0.74)
        XCTAssertNotNil(before)
        XCTAssertNotNil(low)
        XCTAssertNotNil(slider.value as? String)
        XCTAssertNotEqual(low,slider.value as? String)
    }
    @MainActor private func toggle(_ a:XCUIApplication,_ id:String) {
        let b=ready(a,id)
        let prior=b.isSelected
        b.tap()
        XCTAssertNotEqual(b.isSelected,prior)
        b.tap()
        XCTAssertEqual(b.isSelected,prior)
    }

    @MainActor func testMutedTrialGuard() throws {
        let a=try existing("muted")
        defer { finish(a) }
        tap(a,"settings-voice-min"); wait(a,"settings-voice","value == %@","0%")
        for _ in 0..<2 {
            let muted=ready(a,"settings-voice").value as? String == "0%"
            guard muted, ready(a,"live-voice-trial").label == "本机生成试听" else { XCTFail("Unsafe trial precondition"); return }
            tap(a,"live-voice-trial")
            wait(a,"live-voice-state","label CONTAINS %@","配音音量为零")
        }
        tap(a,"settings-voice-max"); wait(a,"settings-voice","value == %@","100%")
    }
    @MainActor func testAudioReference() throws {
        let a=try existing("reference")
        defer { finish(a) }
        tap(a,"voice-preview"); enabled(a,"reference-stop",true)
        wait(a,"voice-preview","value CONTAINS %@","ja-master-check@100:")
        tap(a,"reference-stop"); enabled(a,"reference-stop",false)
        tap(a,"reference-play-1"); enabled(a,"reference-stop",true)
        wait(a,"reference-play-1","value CONTAINS %@","ja-sample-check@100:")
        tap(a,"reference-stop"); enabled(a,"reference-stop",false)
    }
    @MainActor func testMusicEffects() throws {
        let a=try existing("effects")
        defer { finish(a) }
        adjust(a,"settings-music")
        tap(a,"settings-music-min"); wait(a,"settings-music","value == %@","0%")
        tap(a,"settings-music-max"); wait(a,"settings-music","value == %@","100%")
        tap(a,"settings-music-min"); enabled(a,"settings-preview-music",false)
        tap(a,"settings-music-max"); enabled(a,"settings-preview-music",true)
        tap(a,"settings-preview-music"); enabled(a,"reference-stop",true)
        tap(a,"reference-stop"); enabled(a,"reference-stop",false)
        adjust(a,"settings-effects")
        tap(a,"settings-effects-min"); wait(a,"settings-effects","value == %@","0%")
        tap(a,"settings-effects-max"); wait(a,"settings-effects","value == %@","100%")
        tap(a,"settings-effects-min"); enabled(a,"settings-preview-effect",false)
        tap(a,"settings-effects-max"); enabled(a,"settings-preview-effect",true)
        tap(a,"settings-preview-effect"); enabled(a,"reference-stop",true)
        tap(a,"reference-stop"); enabled(a,"reference-stop",false)
    }
    @MainActor func testChannel0() throws {
        let a=try existing("channel0")
        defer { finish(a) }
        adjust(a,"settings-voice")
        tap(a,"settings-voice-min"); wait(a,"settings-voice","value == %@","0%")
        tap(a,"settings-voice-max"); wait(a,"settings-voice","value == %@","100%")
    }
    @MainActor func testChannel1() throws {
        let a=try existing("channel1")
        defer { finish(a) }
        adjust(a,"settings-女声音量")
        tap(a,"settings-女声音量-min"); wait(a,"settings-女声音量","value == %@","0%")
        tap(a,"settings-女声音量-max"); wait(a,"settings-女声音量","value == %@","100%")
    }
    @MainActor func testChannel2() throws {
        let a=try existing("channel2")
        defer { finish(a) }
        adjust(a,"settings-男声音量")
        tap(a,"settings-男声音量-min"); wait(a,"settings-男声音量","value == %@","0%")
        tap(a,"settings-男声音量-max"); wait(a,"settings-男声音量","value == %@","100%")
    }
    @MainActor func testChannel3() throws {
        let a=try existing("channel3")
        defer { finish(a) }
        adjust(a,"settings-其他角色")
        tap(a,"settings-其他角色-min"); wait(a,"settings-其他角色","value == %@","0%")
        tap(a,"settings-其他角色-max"); wait(a,"settings-其他角色","value == %@","100%")
    }
    @MainActor func testRate() throws {
        let a=try existing("rate")
        defer { finish(a) }
        adjust(a,"settings-播放倍速")
    }
    @MainActor func testTurnOptions() throws {
        let a=try existing("options")
        defer { finish(a) }
        toggle(a,"setting-option-stopOnTurn")
        toggle(a,"setting-option-hideDuringSpeech")
    }
    @MainActor func testRoleReference() throws {
        let a=try existing("role")
        defer { finish(a) }
        tap(a,"tuning-reference"); enabled(a,"tuning-stop",true)
        wait(a,"tuning-reference","value CONTAINS %@","ja-sample-check@100:")
        tap(a,"tuning-stop"); enabled(a,"tuning-stop",false)
        adjust(a,"tuning-gain")
        tap(a,"tuning-gain-min"); wait(a,"tuning-gain","value == %@","0%")
        tap(a,"tuning-gain-max"); wait(a,"tuning-gain","value == %@","100%")
    }
    @MainActor func testPitchzh() throws {
        let a=try existing("pitchzh")
        defer { finish(a) }
        adjust(a,"tuning-pitch-zh")
    }
    @MainActor func testPitchja() throws {
        let a=try existing("pitchja")
        defer { finish(a) }
        adjust(a,"tuning-pitch-ja")
    }
    @MainActor func testNarrationCaption() throws {
        let a=try existing("narrator")
        defer { finish(a) }
        tap(a,"narration-ja"); wait(a,"tuning-preview-caption","label == %@","テスト")
        tap(a,"narration-zh"); wait(a,"tuning-preview-caption","label == %@","测试")
        tap(a,"narration-off"); wait(a,"tuning-preview-caption","label == %@","测试")
        tap(a,"narration-follow"); wait(a,"tuning-preview-caption","label == %@","测试")
    }
    @MainActor func testMusicAndLibrary() throws {
        let a=try existing("library")
        defer { finish(a) }
        XCTAssertTrue(a.wait(for:.runningForeground,timeout:15))
        XCTAssertTrue(el(a,"sound-library").waitForExistence(timeout:18))
        XCTAssertTrue(el(a,"music-volume").waitForExistence(timeout:8))
        adjust(a,"music-volume")
        tap(a,"music-volume-min"); wait(a,"music-volume","value == %@","0%")
        tap(a,"music-volume-max"); wait(a,"music-volume","value == %@","100%")
        tap(a,"sound-library"); enabled(a,"sound-item-0",true)
        tap(a,"sound-item-0"); wait(a,"sound-count","value CONTAINS %@","ja-library-check@100:solo:file")
        tap(a,"sound-stop"); enabled(a,"sound-stop",false)
        tap(a,"sound-section-effect"); enabled(a,"sound-item-0",true)
        tap(a,"sound-item-0"); wait(a,"sound-count","value CONTAINS %@","ja-effect-check@100:solo:file")
        tap(a,"sound-stop"); enabled(a,"sound-stop",false)
        tap(a,"sound-back"); enabled(a,"sound-library",true)
        tap(a,"panel-done"); enabled(a,"music",true)
    }
}
/// Project measured points into the same XCUICoordinate space used by the
/// application. Keep drags inside the current list, clear of navigation bars.
private enum Motion9 {
    static func scroll(in bounds:CGRect,window:CGRect,down:Bool) -> (x:CGFloat,start:CGFloat,end:CGFloat)? {
        guard window.width.isFinite,window.height.isFinite,!window.isEmpty else { return nil }
        let box=bounds.intersection(window.insetBy(dx:8,dy:18))
        guard box.width>=28,box.height>=36 else { return nil }
        let x=(box.minX+min(35,box.width*0.16)-window.minX)/window.width
        let high=(box.minY+box.height*0.24-window.minY)/window.height
        let low=(box.maxY-box.height*0.24-window.minY)/window.height
        guard high<low,high>0,low<1,x>0,x<1 else { return nil }
        return (x,down ? high:low,down ? low:high)
    }

    // Read the displayed units. Native SwiftUI sliders commonly announce
    // percent even when the adjacent readout is in milliseconds or points.
    static func position(_ raw:String,id:String) -> CGFloat? {
        let text=raw.filter { !$0.isWhitespace }.replacingOccurrences(of:"％",with:"%")
            .replacingOccurrences(of:"−",with:"-")
        let value:Double
        if text.hasSuffix("%"), let percent=Double(text.dropLast()) {
            value=percent/100
        } else if id=="settings-文字大小",text.hasSuffix("pt"),let size=Double(text.dropLast(2)) {
            value=(size-16)/16
        } else if id.hasPrefix("inspector-pitch-"),let pitch=Double(text.replacingOccurrences(of:"半音",with:"")) {
            value=(pitch+4)/8
        } else {
            let bounds:ClosedRange<Double>
            switch id {
            case "text-interval": bounds=0...100
            case "auto-interval": bounds=500...8500
            case "insert-interval": bounds=500...2000
            default: return nil
            }
            if text=="立即" && bounds.lowerBound==0 { return 1 }
            guard text.hasSuffix("ms") || text.hasSuffix("毫秒"),
                  let duration=Double(text.dropLast(2)) else { return nil }
            value=(bounds.upperBound-duration)/(bounds.upperBound-bounds.lowerBound)
        }
        guard value.isFinite,(0...1).contains(value) else { return nil }
        return CGFloat(value)
    }

    static func thumb(_ position:CGFloat,width:CGFloat) -> CGFloat? {
        guard (0...1).contains(position),width.isFinite,width>=44 else { return nil }
        // UISlider's thumb centre remains inset even at the two endpoints.
        let inset=min(16,width/4)
        return (inset+position*(width-2*inset))/width
    }
}

/// Percent for volume, a signed semitone value for pitch, and a playback
/// multiplier for rate. Read the visible units before moving the thumb.
private enum AudioScale {
    static func scroll(_ pane:CGRect,in screen:CGRect,advance:Bool,avoid:CGRect)
        -> (start:CGPoint,end:CGPoint)? {
        guard screen.width.isFinite,screen.height.isFinite,!screen.isEmpty else { return nil }
        let content=pane.intersection(screen.insetBy(dx:12,dy:20))
        guard content.width>=64,content.height>=70 else { return nil }
        // The first few points of the pane form a gutter outside game sliders.
        let x=content.minX+3
        let top=content.minY+content.height*0.24,bottom=content.maxY-content.height*0.24
        let path=CGRect(x:x-2,y:top,width:4,height:bottom-top)
        guard !avoid.intersects(path) else { return nil }
        let p=CGPoint(x:(x-screen.minX)/screen.width,y:(top-screen.minY)/screen.height)
        let q=CGPoint(x:p.x,y:(bottom-screen.minY)/screen.height)
        return advance ? (q,p):(p,q)
    }

    static func position(_ text:String,id:String) -> CGFloat? {
        let raw=text.filter { !$0.isWhitespace }.replacingOccurrences(of:"−",with:"-")
        if id=="settings-播放倍速" {
            guard raw.hasSuffix("×"),let rate=Double(raw.dropLast()),
                  rate.isFinite,(0.5...2).contains(rate) else { return nil }
            return CGFloat((rate-0.5)/1.5)
        }
        if id=="tuning-pitch-ja" || id=="tuning-pitch-zh" {
            guard let pitch=Double(raw),pitch.isFinite,(-4...4).contains(pitch) else { return nil }
            return CGFloat((pitch+4)/8)
        }
        return Motion9.position(raw,id:id)
    }
}

#endif
