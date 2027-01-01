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
        guard ready({ state.exists && state.value as? String=="0" && app.frame.width>app.frame.height &&
                       button.exists && button.isEnabled && button.isHittable &&
                       stage.count==1 && image.isHittable }),
              app.buttons.matching(identifier:"portrait-export").count==1,
              app.staticTexts.matching(identifier:"x13-state").count==1 else{throw Stop.entry}
        log(4)
        if n==2 {
            // Exercise the right panel and both image gestures on the same
            // single, neutral pose. No earlier selected pose may be saved.
            let start=image.frame
            let selector=app.buttons["portrait-position-1"]
            let x=selector.frame.midX
            guard x > start.maxX && selector.isSelected && button.frame.maxX<=start.minX+1 else {
                throw Stop.placement
            }
            for slot in [0,2,1] {
                let choices=app.buttons.matching(identifier:"portrait-position-\(slot)")
                let target=choices.firstMatch
                guard choices.count==1 && target.isEnabled && target.isHittable else {throw Stop.placement}
                target.tap()
                guard ready({ target.isSelected && abs(selector.frame.midX-x)<=1 &&
                              image.exists && abs(image.frame.midX-start.midX)<=1 }) else {
                    throw Stop.placement
                }
            }
            guard image.isHittable else {throw Stop.cycle}
            image.tap()
            guard ready({ !button.exists && !selector.exists && stage.count==1 && image.isHittable &&
                          image.frame.width>=start.width-1 && image.frame.height>=start.height-1 }) else {
                throw Stop.cycle
            }
            let wide=image.frame, screen=app.frame
            guard abs(wide.width-wide.height*23/13)<=2,
                  screen.insetBy(dx:-1,dy:-1).contains(wide) else {throw Stop.cycle}
            if screen.width/screen.height>2 && abs(wide.maxY-screen.maxY)>2 {throw Stop.cycle}
            image.tap()
            guard ready({ button.exists && button.isEnabled && button.isHittable &&
                          selector.exists && selector.isSelected && abs(selector.frame.midX-x)<=1 }) else {throw Stop.cycle}
        }
        guard button.isHittable && button.isEnabled && state.value as? String=="0" else {throw Stop.state}
        button.tap()
        log(5)
        let end=ProcessInfo.processInfo.systemUptime+25
        var code=0
        while ProcessInfo.processInfo.systemUptime<end {
            guard state.exists,let s=state.value as? String,let v=Int(s),(0...136).contains(v) else{throw Stop.state}
            code=v
            if v>=99 {break}
            RunLoop.current.run(until:Date().addingTimeInterval(0.1))
        }
        log(6,code)
        guard code==99, button.exists, !button.isEnabled else{throw Stop.save}
        log(7)
    }
    @MainActor func testExport01Indexed()throws {try sample(1)}
    @MainActor func testExport02Cropped()throws {try sample(2)}
}
