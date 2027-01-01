import XCTest
import Foundation

final class FairiesUITests:XCTestCase {
    enum Stop:Error { case scope,entry,state,save,placement,cycle }

    @MainActor private func sample(_ n:Int)throws {
        continueAfterFailure=false
        func log(_ phase:Int,_ code:Int=0) {
            _=fflush(nil)
            FileHandle.standardOutput.write(Data("X13 \(n) \(phase) \(code)\n".utf8))
        }
        func ready(_ condition:()->Bool) -> Bool {
            let end=ProcessInfo.processInfo.systemUptime+15
            repeat {
                if condition() { return true }
                RunLoop.current.run(until:Date().addingTimeInterval(0.12))
            } while ProcessInfo.processInfo.systemUptime<end
            return condition()
        }
        log(1)
        let app=XCUIApplication()
        let e=ProcessInfo.processInfo.environment
        guard let tag=e["SIMULATOR_DEVICE_NAME"],let token=UUID(uuidString:String(tag.dropFirst(11))),
              tag=="PhotoProbe-"+token.uuidString.lowercased(),let d=e["SIMULATOR_UDID"],UUID(uuidString:d) != nil else{throw Stop.scope}
        app.launchArguments=["-X13",String(n),"-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN",
                             "-RendererFreshCapture","YES","-pictureLayout",n == 1 ? "adaptive":"maximize"]
        XCUIDevice.shared.orientation = .landscapeLeft
        log(2)
        app.launch()
        defer {app.terminate()}
        log(3)
        let button=app.buttons["portrait-export"]
        let state=app.staticTexts["x13-state"]
        let stage=app.descendants(matching:.any).matching(identifier:"portrait-stage")
        let image=stage.firstMatch
        // Require two consecutive fresh AX snapshots around a stable control.
        // Never repeat the save tap, even if the first response is late.
        func settled(_ condition:()->Bool) -> Bool {
            var good=false
            return ready {
                let before=good
                good=condition()
                return before && good
            }
        }
        guard settled({ state.exists && state.value as? String=="0" && app.frame.width>app.frame.height &&
                       button.exists && button.isEnabled && button.isHittable &&
                       stage.count==1 && image.isHittable }),
              app.buttons.matching(identifier:"portrait-export").count==1,
              app.staticTexts.matching(identifier:"x13-state").count==1 else{throw Stop.entry}
        log(4)
        if n==2 {
            // Exercise the right panel and both image gestures on the same
            // single, neutral pose. No earlier selected pose may be saved.
            let selector=app.buttons["portrait-position-1"]
            func placementOK() -> Bool {
                guard selector.exists && button.exists && image.exists else {return false}
                let screen=app.frame, scene=image.frame, control=selector.frame, save=button.frame
                guard !control.isEmpty && !save.isEmpty && !scene.isEmpty &&
                      screen.width>screen.height && screen.height>0 else {return false}
                // This 23:13 sample uses a lower tray on the selected iPad.
                // Keep tools to the left of that tray's options. On the phone
                // its two side rails must stay clear of the whole canvas.
                if screen.width*13<screen.height*23 {
                    return control.minY>=scene.maxY-1 && save.minY>=scene.maxY-1 &&
                           save.maxX<=control.minX+1
                }
                return control.midX>scene.maxX && save.maxX<=scene.minX+1
            }
            guard settled({ placementOK() && selector.isSelected }) else {
                log(5,1);throw Stop.placement
            }
            let start=image.frame, panel=selector.frame
            func samePlacement() -> Bool {
                guard placementOK() else {return false}
                let scene=image.frame, control=selector.frame
                return abs(control.midX-panel.midX)<=1 && abs(control.midY-panel.midY)<=1 &&
                       abs(scene.midX-start.midX)<=1 && abs(scene.midY-start.midY)<=1
            }
            for slot in [0,2,1] {
                let choices=app.buttons.matching(identifier:"portrait-position-\(slot)")
                let target=choices.firstMatch
                guard ready({ choices.count==1 && target.isEnabled && target.isHittable }) else {
                    log(5,2+slot);throw Stop.placement
                }
                target.tap()
                guard settled({ target.exists && target.isSelected && samePlacement() }) else {
                    log(5,5+slot);throw Stop.placement
                }
            }
            guard ready({image.exists && image.isHittable}) else {log(5,8);throw Stop.cycle}
            image.tap()
            guard settled({
                guard !button.exists && !selector.exists && stage.count==1 && image.isHittable else {return false}
                let wide=image.frame,screen=app.frame
                guard screen.height>0 && wide.width>=start.width-1 && wide.height>=start.height-1 &&
                      abs(wide.width-wide.height*23/13)<=2 &&
                      screen.insetBy(dx:-1,dy:-1).contains(wide) else {return false}
                return screen.width/screen.height<=2 || abs(wide.maxY-screen.maxY)<=2
            }) else {log(5,9);throw Stop.cycle}
            image.tap()
            guard settled({ samePlacement() && button.isEnabled && button.isHittable &&
                             selector.isSelected }) else {
                log(5,10);throw Stop.cycle
            }
        }
        guard settled({ button.exists && button.isHittable && button.isEnabled && state.exists &&
                        state.value as? String=="0" && app.buttons.matching(identifier:"portrait-export").count==1 })
        else {log(5,11);throw Stop.state}
        button.tap()
        log(5)
        let end=ProcessInfo.processInfo.systemUptime+25
        var code=0
        while true {
            guard state.exists,let s=state.value as? String,let v=Int(s),(0...136).contains(v) else{throw Stop.state}
            code=v
            let remaining=end-ProcessInfo.processInfo.systemUptime
            if v>=99 || remaining<=0 {break}
            RunLoop.current.run(until:Date().addingTimeInterval(min(0.1,remaining)))
        }
        log(6,code)
        guard code==99 && ready({button.exists && !button.isEnabled && state.exists &&
                                 state.value as? String=="99"}) else {throw Stop.save}
        log(7)
    }
    @MainActor func testExport01Indexed()throws {try sample(1)}
    @MainActor func testExport02Cropped()throws {try sample(2)}
}
