#if os(iOS) && targetEnvironment(simulator)
import XCTest
import UIKit
import Foundation

// XCUI test candidate only. Keep scroll and drag in the window that owns
// the exact slider. A visible sliver may be hittable but cannot own a drag.
@MainActor private enum AudioContact8 {
    static let controls:Set<String> = ["settings-music","settings-effects","settings-voice","settings-女声音量","settings-男声音量","settings-其他角色","settings-播放倍速","tuning-gain","tuning-pitch-zh","tuning-pitch-ja","music-volume"]
    static func owner(_ a:XCUIApplication,_ id:String)->XCUIElement? {
        let windows=id.isEmpty ? a.windows : a.windows.containing(.any,identifier:id)
        guard windows.count==1 else { return nil }
        let w=windows.firstMatch
        guard w.exists else { return nil }
        let r=w.frame
        guard !r.isEmpty,r.minX.isFinite,r.minY.isFinite,r.width.isFinite,r.height.isFinite,
              r.width>r.height else { return nil }
        return w
    }
    static func fits(_ p:CGPoint,_ expected:CGPoint,_ visible:CGRect)->Bool {
        visible.contains(p) && abs(p.x-expected.x)<=1.5 && abs(p.y-expected.y)<=1.5
    }
    // Some landscape runners report screenPoint in the fixed screen axes.
    // Verify three independent points on THIS window without sending input.
    // Only convert measurements. The original normalized drag is unchanged.
    enum Axes:CaseIterable {
        case direct, quarterLeft, quarterRight
        func local(_ point:CGPoint,in box:CGRect)->CGPoint {
            switch self {
            case .direct: return point
            case .quarterLeft: return CGPoint(x:point.y,y:box.height-point.x)
            case .quarterRight: return CGPoint(x:box.width-point.y,y:point.x)
            }
        }
    }
    static func axes(_ window:XCUIElement,_ screen:CGRect)->Axes? {
        guard screen.width.isFinite,screen.height.isFinite,screen.width>screen.height,screen.height>=44 else { return nil }
        // A nonzero window origin is not sufficient to infer the size of its
        // containing display. Do not infer a rotation for such a window.
        var candidates:[Axes]=screen.origin == .zero ? Axes.allCases:[.direct]
        for vector in [CGVector(dx:0.25,dy:0.25),CGVector(dx:0.75,dy:0.25),CGVector(dx:0.25,dy:0.75)] {
            let fixed=window.coordinate(withNormalizedOffset:vector).screenPoint
            let expected=CGPoint(x:screen.minX+screen.width*vector.dx,y:screen.minY+screen.height*vector.dy)
            candidates.removeAll { !fits($0.local(fixed,in:screen),expected,screen) }
            if candidates.isEmpty { return nil }
        }
        return candidates.count==1 ? candidates.first:nil
    }
    static func visible(_ window:XCUIElement,_ id:String) -> CGRect? {
        let bounds=window.frame
        let hosts=window.scrollViews.containing(.any,identifier:id).allElementsBoundByIndex
        guard !hosts.isEmpty || id=="music-volume" else { return nil }
        var common=bounds
        for host in hosts {
            guard host.exists else { return nil }
            common=common.intersection(host.frame)
        }
        return common.isEmpty ? nil:common
    }

    static func active(_ a:XCUIApplication,_ id:String) -> Bool {
        a.state == .runningForeground && a.keyboards.count==0 && a.alerts.count==0 &&
        a.descendants(matching:.any).matching(identifier:id).count==1
    }

    // A 52% sweep can alternate between clipped edges when the visible
    // height barely exceeds one row. Bound the travel, not the hit area.
    static func scroll(_ frame:CGRect,in visible:CGRect,window:CGRect,avoiding output:CGRect)
        -> (start:CGPoint,end:CGPoint)? {
        guard visible.width>=frame.width,visible.height>=frame.height,
              frame.minX>=visible.minX,frame.maxX<=visible.maxX,
              let path=AudioScale.scroll(visible,in:window,advance:frame.midY>visible.midY,
                                         avoid:output) else { return nil }
        let up=path.start.y>path.end.y
        let room=visible.height-frame.height-2
        let travel=min(abs(path.start.y-path.end.y)*window.height,room)
        guard travel>=12 else { return nil }
        return (path.start,CGPoint(x:path.start.x,y:path.start.y+(up ? -travel:travel)/window.height))
    }
}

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
    // Bounded identifiers and normalized thousandths only. No extra AX
    // queries, no per-iteration prints, no user-facing values or attachments.
    @MainActor private var traceCase=0
    @MainActor private var traceSequence=0
    @MainActor private func audioTrace(_ phase:Int,_ id:String="",_ prior:CGFloat?=nil,
                                       _ goal:CGFloat?=nil,_ actual:CGFloat?=nil) {
        let identifiers=["chapters", "live-voice-state", "live-voice-trial", "music",
                         "music-volume", "music-volume-max", "music-volume-min", "narration-follow",
                         "narration-ja", "narration-off", "narration-zh", "panel-done",
                         "reference-play-1", "reference-stop", "setting-option-hideDuringSpeech", "setting-option-stopOnTurn",
                         "settings", "settings-effects", "settings-effects-max", "settings-effects-min",
                         "settings-music", "settings-music-max", "settings-music-min", "settings-preview-effect",
                         "settings-preview-music", "settings-tab-0", "settings-tab-3", "settings-voice",
                         "settings-voice-max", "settings-voice-min", "settings-其他角色", "settings-其他角色-max",
                         "settings-其他角色-min", "settings-女声音量", "settings-女声音量-max", "settings-女声音量-min",
                         "settings-播放倍速", "settings-男声音量", "settings-男声音量-max", "settings-男声音量-min",
                         "sound-back", "sound-count", "sound-item-0", "sound-library",
                         "sound-section-effect", "sound-stop", "system-volume-slider", "tuning-gain",
                         "tuning-gain-max", "tuning-gain-min", "tuning-pitch-ja", "tuning-pitch-zh",
                         "tuning-preview-caption", "tuning-reference", "tuning-stop", "voice-preview"]
        func scaled(_ value:CGFloat?) -> Int {
            guard let value,value.isFinite,(0...1).contains(value) else { return -1 }
            return Int((value*1000).rounded())
        }
        let key=identifiers.firstIndex(of:id).map { $0+1 } ?? 0
        traceSequence+=1
        print("AUDIO8V1 \(traceCase) \(traceSequence) \(phase) \(key) \(scaled(prior)) \(scaled(goal)) \(scaled(actual))")
    }
    @MainActor private var beforeOrientation:UIDeviceOrientation = .unknown
    @MainActor private func existing(_ token:String) throws -> XCUIApplication {
        continueAfterFailure=false
        let known=["muted", "reference", "effects", "channel0", "channel1", "channel2", "channel3", "rate", "options", "role", "pitchzh", "pitchja", "narrator", "library"]
        traceCase=known.firstIndex(of:token).map { $0+1 } ?? 0
        traceSequence=0
        audioTrace(1)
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
        if token=="pitchzh" { a.launchArguments.append("-ShortTake137") }
        print("AUDIO8 opening "+token)
        audioTrace(2)
        a.launch()
        audioTrace(3)
        XCTAssertTrue(a.wait(for:.runningForeground,timeout:32),token)
        let menu=token=="library" ? "chapters":"settings"
        audioTrace(4,menu)
        let window=a.windows.containing(.button,identifier:menu).firstMatch
        XCTAssertTrue(a.buttons.matching(identifier:menu).firstMatch.waitForExistence(timeout:45),token)
        audioTrace(5,menu)
        XCTAssertTrue(window.waitForExistence(timeout:18),token)
        audioTrace(6,menu)
        XCTAssertGreaterThan(window.frame.width,window.frame.height,token)
        audioTrace(7,menu)
        openTitle(a,menu)
        if token=="library" { tap(a,"music") }
        else {
            XCTAssertTrue(el(a,"settings-tab-0").waitForExistence(timeout:9),token)
            audioTrace(10,"settings-tab-0")
            if ["role","pitchzh","pitchja","narrator"].contains(token) {
                tap(a,"settings-tab-3")
                XCTAssertTrue(el(a,"settings-tab-3").isSelected,token)
                let probe=token=="narrator" ? "narration-ja":"tuning-reference"
                audioTrace(11,probe)
                XCTAssertTrue(el(a,probe).waitForExistence(timeout:8),probe)
            } else {
                XCTAssertTrue(el(a,"settings-tab-0").isSelected,token)
            }
        }
        print("AUDIO8 reached "+token)
        audioTrace(12,menu)
        return a
    }
    @MainActor private func finish(_ a:XCUIApplication) {
        audioTrace(38)
        a.terminate()
        XCTAssertTrue(a.wait(for:.notRunning,timeout:12))
        audioTrace(39)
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
                    if frame==last { audioTrace(8,id); item.tap(); audioTrace(9,id); return }
                }
            }
            last=frame
            RunLoop.current.run(until:Date().addingTimeInterval(0.12))
        } while Date()<limit
        XCTFail("Title unavailable "+id)
    }
    @MainActor private func revealSlider(_ a:XCUIApplication,_ id:String) {
        guard id != "music-volume" else { return }
        let slider=el(a,id)
        for _ in 0..<9 {
            guard slider.exists,let window=AudioContact8.owner(a,id),
                  let visible=AudioContact8.visible(window,id) else { return }
            let frame=slider.frame, screen=window.frame
            guard !frame.isEmpty else { return }
            // Allow a fully exposed row to become hittable in place.
            if visible.contains(frame) { return }
            guard slider.isEnabled,slider.elementType == .slider,slider.identifier==id else { return }
            let system=el(a,"system-volume-slider")
            let output=system.exists ? system.frame:CGRect.null
            guard let path=AudioContact8.scroll(frame,in:visible,window:screen,avoiding:output),
                  let axes=AudioContact8.axes(window,screen) else {
                XCTFail("Unsafe audio pane")
                return
            }
            guard sweepAudio(window,id,path,check:{ fixedA,fixedB in
                let p=axes.local(fixedA,in:screen),q=axes.local(fixedB,in:screen)
                let from=CGPoint(x:screen.minX+screen.width*path.start.x,y:screen.minY+screen.height*path.start.y)
                let to=CGPoint(x:screen.minX+screen.width*path.end.x,y:screen.minY+screen.height*path.end.y)
                let sweep=CGRect(x:min(p.x,q.x)-2,y:min(p.y,q.y),width:abs(p.x-q.x)+4,height:abs(p.y-q.y))
                return AudioContact8.fits(p,from,visible) && AudioContact8.fits(q,to,visible) &&
                    abs(q.x-p.x)<=2 && abs(q.y-p.y)>10 && (p.y<q.y)==(from.y<to.y) &&
                    !output.intersects(sweep) && AudioContact8.active(a,id) &&
                    AudioContact8.owner(a,id)?.frame==screen && AudioContact8.visible(window,id)==visible &&
                    slider.exists && slider.frame==frame && window.frame==screen &&
                    (system.exists ? system.frame:CGRect.null)==output
            }) else { return }
        }
    }

    @MainActor @discardableResult private func sweepAudio(_ window:XCUIElement,_ id:String,
                           _ path:(start:CGPoint,end:CGPoint),check:((CGPoint,CGPoint)->Bool)?=nil) -> Bool {
        let start=window.coordinate(withNormalizedOffset:CGVector(dx:path.start.x,dy:path.start.y))
        let end=window.coordinate(withNormalizedOffset:CGVector(dx:path.end.x,dy:path.end.y))
        if let check {
            let fixedA=start.screenPoint,fixedB=end.screenPoint
            guard check(fixedA,fixedB),start.screenPoint==fixedA,end.screenPoint==fixedB else {
                XCTFail("Unstable audio pane"); return false
            }
        }
        audioTrace(14,id)
        start.press(forDuration:0.05,thenDragTo:end,withVelocity:.slow,thenHoldForDuration:0.15)
        audioTrace(15,id)
        return true
    }
    @MainActor private func reveal(_ a:XCUIApplication,_ id:String) {
        let e=el(a,id)
        if AudioContact8.controls.contains(id) && e.exists { revealSlider(a,id); return }
        let tuning=id.hasPrefix("tuning-") || id.hasPrefix("narration-")
        let audio=id.hasPrefix("setting") && !id.hasPrefix("settings-tab-")
            || id.hasPrefix("live-voice-") || id=="voice-preview"
        guard tuning || audio else { return }
        let owner=a.scrollViews.containing(.any,identifier:id).firstMatch
        let frame=a.frame
        for _ in 0..<9 {
            if AudioContact8.controls.contains(id) && e.exists { revealSlider(a,id); return }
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
            sweepAudio(a,id,path)
        }
    }
    @MainActor private func ready(_ a:XCUIApplication,_ id:String)->XCUIElement {
        let e=el(a,id)
        audioTrace(13,id)
        if !e.exists { _=e.waitForExistence(timeout:1) }
        reveal(a,id)
        let limit=Date().addingTimeInterval(12)
        repeat {
            if e.exists && e.isEnabled && e.isHittable && !e.frame.isEmpty {
                audioTrace(16,id)
                XCTAssertEqual(a.descendants(matching:.any).matching(identifier:id).count,1,id)
                audioTrace(17,id)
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
        audioTrace(24,id,nil,target)
        let frame=slider.exists ? slider.frame:CGRect.null
        guard slider.exists,slider.isHittable,slider.isEnabled,slider.elementType == .slider,
              slider.identifier==id,id != "system-volume-slider",a.frame.contains(frame),
              let before=level(a,slider,id),
              let x=Motion9.thumb(before,width:frame.width),
              let y=Motion9.thumb(target,width:frame.width) else {
            XCTFail("Unreadable slider "+id)
            return
        }
        audioTrace(25,id,before,target)
        guard let window=AudioContact8.owner(a,id),
              let visible=AudioContact8.visible(window,id),
              visible.contains(frame) else { XCTFail("Clipped audio control"); return }
        let screen=window.frame
        guard let axes=AudioContact8.axes(window,screen) else { XCTFail("Unstable audio orientation"); return }
        let from=CGPoint(x:frame.minX+frame.width*x,y:frame.midY)
        let to=CGPoint(x:frame.minX+frame.width*y,y:frame.midY)
        let start=window.coordinate(withNormalizedOffset:CGVector(dx:(from.x-screen.minX)/screen.width,
                                                                dy:(from.y-screen.minY)/screen.height))
        let end=window.coordinate(withNormalizedOffset:CGVector(dx:(to.x-screen.minX)/screen.width,
                                                              dy:(to.y-screen.minY)/screen.height))
        let fixedA=start.screenPoint,fixedB=end.screenPoint
        let p=axes.local(fixedA,in:screen),q=axes.local(fixedB,in:screen)
        guard frame.contains(p),AudioContact8.fits(p,from,visible),frame.contains(q),
              AudioContact8.fits(q,to,visible),abs(q.y-p.y)<=2,abs(q.x-p.x)>1,
              (q.x>p.x)==(target>before) else { XCTFail("Misdirected audio contact"); return }
        guard AudioContact8.active(a,id),AudioContact8.owner(a,id)?.frame==screen,
              AudioContact8.visible(window,id)==visible,window.frame==screen,
              slider.exists,slider.isHittable,slider.isEnabled,slider.elementType == .slider,
              slider.identifier==id,slider.frame==frame,level(a,slider,id)==before,
              start.screenPoint==fixedA,end.screenPoint==fixedB else {
            XCTFail("Unstable audio control"); return
        }
        let output=el(a,"system-volume-slider")
        if output.exists && output.frame.intersects(slider.frame) {
            XCTFail("Blocked output volume overlap")
            return
        }
        audioTrace(26,id,before,target)
        start.press(forDuration:0.12,thenDragTo:end,withVelocity:.slow,thenHoldForDuration:0.20)
        let deadline=Date().addingTimeInterval(8)
        audioTrace(27,id,before,target)
        var observed:CGFloat?
        repeat {
            observed=level(a,slider,id)
            if let value=observed,abs(value-target)<=0.12,
               target>before ? value>before : value<before { audioTrace(28,id,before,target,value); return }
            RunLoop.current.run(until:Date().addingTimeInterval(0.12))
        } while Date()<deadline
        audioTrace(29,id,before,target,observed)
        XCTFail("Slider failed to move "+id+" to "+String(Double(target)))
    }
    @MainActor private func tap(_ a:XCUIApplication,_ id:String) {
        print("AUDIO8 tap "+id)
        ready(a,id).tap()
        audioTrace(18,id)
        if id.hasPrefix("narration-") {
            let limit=Date().addingTimeInterval(4)
            repeat {
                if el(a,id).isSelected { break }
                RunLoop.current.run(until:Date().addingTimeInterval(0.1))
            } while Date()<limit
            audioTrace(37,id)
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
        audioTrace(19,id)
        let p=XCTNSPredicateExpectation(predicate:NSPredicate(format:condition,value),object:e)
        XCTAssertEqual(XCTWaiter.wait(for:[p],timeout:5),.completed,id)
    }
    @MainActor private func enabled(_ a: XCUIApplication,_ id:String,_ value:Bool) {
        let e=el(a,id)
        audioTrace(20,id)
        XCTAssertTrue(e.waitForExistence(timeout:4))
        let p=XCTNSPredicateExpectation(predicate:NSPredicate(format:"enabled == %@",NSNumber(value:value)),object:e)
        XCTAssertEqual(XCTWaiter.wait(for:[p],timeout:4),.completed,id)
    }
    @MainActor private func adjust(_ a:XCUIApplication,_ id:String) {
        let slider=ready(a,id)
        audioTrace(21,id)
        XCTAssertEqual(slider.elementType,.slider)
        audioTrace(22,id)
        let before=slider.value as? String
        guard let initial=level(a,slider,id) else { XCTFail("Unknown unit "+id); return }
        audioTrace(23,id,initial)
        if initial<0.40 { drag(a,slider,id,0.84) }
        drag(a,slider,id,0.26)
        let low=slider.value as? String
        drag(a,slider,id,0.74)
        audioTrace(30,id)
        XCTAssertNotNil(before)
        XCTAssertNotNil(low)
        XCTAssertNotNil(slider.value as? String)
        XCTAssertNotEqual(low,slider.value as? String)
        audioTrace(31,id)
    }
    @MainActor private func toggle(_ a:XCUIApplication,_ id:String) {
        let b=ready(a,id)
        let prior=b.isSelected
        audioTrace(32,id,prior ? 1:0)
        b.tap()
        audioTrace(33,id,prior ? 1:0)
        XCTAssertNotEqual(b.isSelected,prior)
        audioTrace(34,id,prior ? 1:0)
        b.tap()
        audioTrace(35,id,prior ? 1:0)
        XCTAssertEqual(b.isSelected,prior)
        audioTrace(36,id,prior ? 1:0)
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
        wait(a,"tuning-reference","value LIKE %@","*zh-digit@100:*:pitch")
        enabled(a,"tuning-stop",true)
        tap(a,"tuning-stop"); enabled(a,"tuning-stop",false)
        print("PITCH137 zh")
    }
    @MainActor func testPitchja() throws {
        let a=try existing("pitchja")
        defer { finish(a) }
        adjust(a,"tuning-pitch-ja")
        wait(a,"tuning-reference","value LIKE %@","*ja-sample-check@100:*:pitch")
        enabled(a,"tuning-stop",true)
        tap(a,"tuning-stop"); enabled(a,"tuning-stop",false)
        print("PITCH137 ja")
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


@MainActor private enum Interaction9 {
    static func title(_ app:XCUIApplication) {
        XCTAssertTrue(app.wait(for:.runningForeground,timeout:32),"foreground after launch")
        let current=XCUIApplication()
        XCTAssertTrue(current.wait(for:.runningForeground,timeout:16),"current application")
        let buttons=current.buttons.matching(identifier:"start")
        let window=current.windows.containing(.button,identifier:"start").firstMatch
        guard buttons.firstMatch.waitForExistence(timeout:38),
              window.waitForExistence(timeout:18) else { XCTFail("missing title window"); return }
        var accepted:CGRect?
        var samples=0
        let deadline=ProcessInfo.processInfo.systemUptime+44
        repeat {
            samples+=1
            let button=buttons.firstMatch
            if current.state == .runningForeground && window.exists && buttons.count==1 &&
                button.exists && button.isHittable && button.isEnabled {
                let screen=window.frame, rect=button.frame
                if screen.width>screen.height && !rect.isEmpty && screen.contains(rect) {
                    if accepted==rect { return }
                    accepted=rect
                } else { accepted=nil }
            } else { accepted=nil }
            pause()
        } while samples<3 || ProcessInfo.processInfo.systemUptime<deadline
        XCTFail("unstable title samples=\(samples)")
    }

    static func pause() {
        RunLoop.current.run(until:Date().addingTimeInterval(0.14))
    }

    static func details(_ app:XCUIApplication,_ id:String,line:UInt) -> String {
        // Only synthetic identifiers and geometry. Do not emit labels, input,
        // accessibility dumps, device identifiers or file paths on failure.
        let matches=app.descendants(matching:.any).matching(identifier:id)
        let count=matches.count
        var text="line=\(line) \(id) matches=\(count) keyboard=\(app.keyboards.count)"
        for i in 0..<min(2,count) {
            let node=matches.element(boundBy:i)
            if !node.exists { continue }
            let frame=node.frame
            let coords=[frame.minX,frame.minY,frame.width,frame.height].map {
                $0.isFinite && abs($0)<50000 ? String(Int($0.rounded())) : "?"
            }
            text += " [\(coords.joined(separator:","))] enabled=\(node.isEnabled) hit=\(node.isHittable)"
        }
        return text
    }

    static func unique(_ app:XCUIApplication,_ id:String,line:UInt) -> XCUIElement {
        let matches=app.descendants(matching:.any).matching(identifier:id)
        let count=matches.count
        if count==1 { return matches.firstMatch }
        // On iOS 26 a navigation bar can publish its host and the single
        // actual button. A second button or any differing bounds still fail.
        if count==2, id=="sheet-back" || id=="panel-done" {
            let buttons=app.buttons.matching(identifier:id)
            let hosts=app.otherElements.matching(identifier:id)
            let toolbar=app.navigationBars.buttons.matching(identifier:id)
            if buttons.count==1 && hosts.count==1 && toolbar.count==1 {
                let rect=buttons.firstMatch.frame
                if !rect.isEmpty && rect==hosts.firstMatch.frame && rect==toolbar.firstMatch.frame {
                    return buttons.firstMatch
                }
            }
        }
        XCTFail("ambiguous control "+details(app,id,line:line))
        return matches.firstMatch
    }

    private static func scrollHost(_ app:XCUIApplication,_ box:String,_ id:String) -> XCUIElement {
        switch box {
        case "@form": return app.collectionViews.firstMatch
        case "@scroll","@first":
            let owner=app.scrollViews.containing(.any,identifier:id).firstMatch
            if owner.exists || box=="@scroll" { return owner.exists ? owner : app.scrollViews.firstMatch }
            // The portrait options grid and the tool buttons scroll separately.
            let tools=["portrait-variant-accessory","portrait-export","portrait-close","portrait-hide"]
            let anchor=tools.contains(id) ? "portrait-close":"actor-list"
            return app.scrollViews.containing(.any,identifier:anchor).firstMatch
        default:
            return app.descendants(matching:.any).matching(identifier:box).firstMatch
        }
    }

    static func ready(_ app:XCUIApplication,_ id:String,box:String="",line:UInt) -> XCUIElement {
        let toolbar=id=="sheet-back" || id=="panel-done"
        let area=(toolbar && box=="generic-menu-list") ? "" : box
        let deadline=ProcessInfo.processInfo.systemUptime+22
        var attempts=0,drags=0
        repeat {
            attempts+=1
            let query=app.descendants(matching:.any).matching(identifier:id)
            let node=toolbar ? app.buttons.matching(identifier:id).firstMatch : query.firstMatch
            let present=node.exists
            if area.isEmpty {
                if present && node.isHittable && node.isEnabled && !node.frame.isEmpty {
                    return unique(app,id,line:line)
                }
                pause()
                continue
            }
            let host=scrollHost(app,area,id)
            guard host.exists else {
                if drags>0 { XCTFail("scroll host lost "+details(app,id,line:line)); return node }
                pause()
                continue
            }
            let viewport=app.frame
            var visible=host.frame.intersection(viewport)
            if area=="@form" || area=="@scroll" || area=="generic-menu-list" {
                let bar=app.navigationBars.firstMatch
                if bar.exists {
                    let top=bar.frame.maxY
                    if top>visible.minY && top<visible.maxY {
                        visible=CGRect(x:visible.minX,y:top,width:visible.width,height:visible.maxY-top)
                    }
                }
            }
            guard !visible.isEmpty && visible.height>=44 else {
                XCTFail("no scroll area "+details(app,id,line:line)); return node
            }
            let rect=present ? node.frame : CGRect.null
            let clip=visible.insetBy(dx:-2,dy:-2)
            if present && !rect.isEmpty && clip.contains(rect) {
                if node.isHittable && node.isEnabled { return unique(app,id,line:line) }
                // A covered or disabled visible control cannot be repaired by
                // dragging. Wait for the actual control to become actionable.
                pause()
                continue
            }
            if present && !rect.isEmpty && rect.minY>=clip.minY && rect.maxY<=clip.maxY {
                XCTFail("horizontal clipping "+details(app,id,line:line)); return node
            }
            guard drags<14 else { break }
            let down=present && !rect.isEmpty && rect.minY<clip.minY
            guard let motion=Motion9.scroll(in:visible,window:viewport,down:down) else {
                XCTFail("unsafe scroll "+details(app,id,line:line)); return node
            }
            let origin=app.coordinate(withNormalizedOffset:CGVector(dx:motion.x,dy:motion.start))
            let end=app.coordinate(withNormalizedOffset:CGVector(dx:motion.x,dy:motion.end))
            origin.press(forDuration:0.08,thenDragTo:end,withVelocity:.slow,thenHoldForDuration:0.16)
            drags+=1
        } while attempts<3 || drags==attempts || ProcessInfo.processInfo.systemUptime<deadline
        XCTFail("unreachable after \(drags) drags "+details(app,id,line:line))
        return app.descendants(matching:.any).matching(identifier:id).firstMatch
    }
}

final class IndependentSessionRoutes8: XCTestCase {
    @MainActor private func item(_ app:XCUIApplication,_ id:String)->XCUIElement {
        app.descendants(matching:.any).matching(identifier:id).firstMatch
    }
    @MainActor private func ready(_ app:XCUIApplication,_ id:String) throws -> XCUIElement {
        let e=Interaction9.ready(app,id,line:#line)
        let w=XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == true AND hittable == true AND enabled == true"),object:e)
        _ = try XCTUnwrap(XCTWaiter.wait(for:[w],timeout:12) == .completed ? e:nil,id)
        return e
    }
    @MainActor private func session() throws -> XCUIApplication {
        let app=XCUIApplication()
        app.launchArguments=["-SessionCheck","-SpeechLocalMandarin","NO","-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"]=UUID().uuidString
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        Interaction9.title(app)
        for id in ["start","next-line","history","panel-done"] { try ready(app,id).tap() }
        _ = try ready(app,"next-line")
        app.terminate()
        XCTAssertTrue(app.wait(for:.notRunning,timeout:14))
        app.launch()
        XCTAssertTrue(app.wait(for:.runningForeground,timeout:32))
        return app
    }
    // Simulators receive a unique empty profile on every launch, except for
    // deliberate relaunches in the same test. No prior app state is required.
    @MainActor private func prepared(_ mode:String) throws -> XCUIApplication {
        let app=XCUIApplication()
        let flags:[String]
        switch mode {
        case "Recall": flags=["-ThirdNavigation"]
        case "Opacity","Expand","Silent": flags=[]
        case "IntroChrome","IntroInspect","IntroLast","IntroSkip": flags=["-R8Intro"]
        case "IntroRetry": flags=["-R8Intro","-R8Retry"]
        case "StaffChrome","StaffInspect","StaffLast","StaffSkip": flags=["-R8Staff"]
        case "StaffRetry": flags=["-R8Staff","-R8Retry"]
        default: fatalError("Unregistered neutral precondition")
        }
        app.launchArguments=["-SessionCheck","-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN",
                             "-SpeechLocalMandarin","NO","-R8"+mode]+flags
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"]=UUID().uuidString
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        XCTAssertTrue(app.wait(for:.runningForeground,timeout:30))
        switch mode {
        case "Opacity","Expand","Silent":
            Interaction9.title(app)
            try ready(app,"start").tap()
        case "IntroLast":
            let next=try ready(app,"intro-next")
            for index in 1...3 {
                let expected=String(index)
                let w=XCTNSPredicateExpectation(predicate:NSPredicate(format:"value == %@ AND enabled == true",expected),
                                                object:next)
                XCTAssertEqual(XCTWaiter.wait(for:[w],timeout:8),.completed)
                if index<3 { next.tap() }
            }
        default: break
        }
        return app
    }

    @MainActor func testR8Expand() throws { NT1.begin(6); defer { NT1.end(6) }
        continueAfterFailure=false
        let app=try prepared("Expand")
        defer { app.terminate() }
        let e0=try ready(app,"expand-dock")
        guard item(app,"expand-dock").exists else { XCTFail("NT1 state 601"); return }; NT1.mark(601,"before"); e0.tap(); NT1.mark(601,"action")
        _ = try ready(app,"reader-menu")
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == false OR hittable == false"),object:e0)],timeout:6),.completed); guard item(app,"reader-menu").exists else { XCTFail("NT1 state 601"); return }; NT1.mark(601,"result")
    }
}

#if canImport(Darwin)
import Darwin
#endif
@MainActor private enum NT1 {
    private static var batch:UInt64=0
    static func begin(_ m:Int) {
        batch=UInt64.random(in:1000000000000000...9999999999999999)
        mark(m,"begin")
    }
    static func mark(_ op:Int,_ phase:String) {
        guard op != 0 else { return }
        _ = fflush(nil); FileHandle.standardOutput.write(Data(("NT1 \(batch) \(op) \(phase)\n").utf8))
    }
    static func end(_ m:Int) { mark(m,"end");batch=0 }
}
#endif
