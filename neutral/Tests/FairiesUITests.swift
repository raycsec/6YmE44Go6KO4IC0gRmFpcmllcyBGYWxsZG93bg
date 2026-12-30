import XCTest
import Foundation
final class FairiesUITests:XCTestCase {
    enum Stop:Error { case scope,entry,state,save }
    @MainActor private func sample(_ n:Int)throws{
        continueAfterFailure=false
        func log(_ phase:Int,_ code:Int=0) {
            _=fflush(nil)
            FileHandle.standardOutput.write(Data("X13 \(n) \(phase) \(code)\n".utf8))
        }
        log(1)
        let app=XCUIApplication()
        let e=ProcessInfo.processInfo.environment
        guard let tag=e["SIMULATOR_DEVICE_NAME"],let token=UUID(uuidString:String(tag.dropFirst(11))),
              tag=="PhotoProbe-"+token.uuidString.lowercased(),let d=e["SIMULATOR_UDID"],UUID(uuidString:d) != nil else{throw Stop.scope}
        app.launchArguments=["-X13",String(n),"-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
        XCUIDevice.shared.orientation = .landscapeLeft
        log(2)
        app.launch()
        defer {app.terminate()}
        log(3)
        let button=app.buttons["x13-export"]
        let state=app.staticTexts["x13-state"]
        guard button.waitForExistence(timeout:15),button.isEnabled,button.isHittable,
              app.buttons.matching(identifier:"x13-export").count==1,
              app.staticTexts.matching(identifier:"x13-state").count==1,
              state.value as? String=="0",app.frame.width>app.frame.height else{throw Stop.entry}
        log(4)
        button.tap()
        log(5)
        let end=Date().addingTimeInterval(25)
        var code=0
        while Date()<end {
            guard state.exists,let s=state.value as? String,let v=Int(s),(0...136).contains(v) else{throw Stop.state}
            code=v
            if v>=99 {break}
            RunLoop.current.run(until:Date().addingTimeInterval(0.1))
        }
        log(6,code)
        guard code==99,!button.isEnabled else{throw Stop.save}
        log(7)
    }
    @MainActor func testExport01Indexed()throws{try sample(1)}
    @MainActor func testExport02Cropped()throws{try sample(2)}
}
