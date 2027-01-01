#if os(iOS) && targetEnvironment(simulator)
import Foundation
import UIKit
import XCTest

final class EV14Tests: XCTestCase {
    @MainActor func testPacePlayback951() { exercise(1) }
    @MainActor func testPaceColdStart952() { exercise(2) }

    @MainActor private func exercise(_ method:Int) {
        continueAfterFailure=false
        let result=FP24Run(method).run()
        if result != 0 { XCTFail(String(result)) }
    }
}

@MainActor private final class FP24Run {
    private let app=XCUIApplication()
    private let profile=UUID().uuidString
    private let method:Int
    private let started=ProcessInfo.processInfo.systemUptime
    private var next:Int
    private var prior=[[Int]]()
    private var now:Double { ProcessInfo.processInfo.systemUptime }
    init(_ method:Int) {
        self.method=method
        next=method*10+1
    }

    private func publish(_ values:[Int]) {
        let elapsed=min(780000,max(0,Int((now-started)*1000)))
        let row=[method,next-method*10,elapsed]+values
        let numeric=row.map { String($0) }.joined(separator:" ")
        FileHandle.standardOutput.write(Data(("FP24 "+numeric+"\n").utf8))
        next+=1
    }
    private func issue(_ code:Int) -> Int {
        publish([next,code == 83 ? 2 : 0,0,0,0,4,code])
        return code
    }
    private func pump(_ seconds:Double) {
        RunLoop.current.run(until:Date().addingTimeInterval(seconds))
    }
    private func launch(_ stage:Int) -> Bool {
        prior=[]
        app.launchArguments=["-VoiceProof","-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN",
                             "-SpeechLocalMandarin","NO"]
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"]=profile
        app.launchEnvironment["FP24_STEP"]=String(stage)
        app.launch()
        return app.wait(for:.runningForeground,timeout:15)
    }
    // Only consume an append-only, bounded integer trace from this launch. No
    // game AX query, tap or isHittable dependency. The bridge is not a button.
    private func collect(through last:Int, timeout:Double) -> Int {
        let deadline=now+timeout
        let bridge=app.descendants(matching:.any).matching(identifier:"fp24-events")
        repeat {
            if app.state != .runningForeground { return issue(next >= 16 && next <= 17 ? 83 : 80) }
            let count=bridge.count
            if count > 1 { return issue(82) }
            if count == 1 {
                let packet=bridge.element(boundBy:0).label
                if !packet.isEmpty && packet != "0" {
                    guard packet.utf8.count <= 400 else { return issue(82) }
                    let rows=packet.split(separator:";",omittingEmptySubsequences:false)
                    guard rows.count >= prior.count && rows.count <= 7 else { return issue(82) }
                    for (i,row) in rows.enumerated() {
                        let fields=row.split(separator:",",omittingEmptySubsequences:false)
                        let values=fields.compactMap { Int($0) }
                        guard fields.count == 7 && values.count == 7 &&
                              row == values.map({String($0)}).joined(separator:",") &&
                              values.allSatisfy({ $0 >= 0 }) &&
                              values[1] <= 2 && values[2] <= 60000 && values[3] <= 99 &&
                              values[4] <= 3 && values[5] <= 4 && values[6] <= 25 else { return issue(82) }
                        if i < prior.count {
                            guard prior[i] == values else { return issue(82) }
                            continue
                        }
                        guard values[0] == next && (values[1] == 1) == (values[6] == 0) &&
                              (values[1] == 2) == (values[6] == 11) else { return issue(82) }
                        prior.append(values)
                        publish(values)
                        if values[1] != 1 { return values[6] }
                        if next > last { return 0 }
                    }
                }
            }
            pump(0.18)
        } while now < deadline
        return issue(next == 16 || next == 17 ? 83 : 81)
    }
    func run() -> Int {
        let device=XCUIDevice.shared
        let orientation=device.orientation
        defer {
            app.terminate()
            if orientation.isLandscape || orientation.isPortrait { device.orientation=orientation }
        }
        device.orientation = .landscapeLeft
        guard launch(method) else { return issue(80) }
        let result=collect(through:method == 1 ? 15 : 21,timeout:42)
        if result != 0 { return result }
        if method == 1 {
            device.press(.home)
            let end=now+8
            while app.state == .runningForeground && now < end { pump(0.1) }
            guard app.state == .runningBackground || app.state == .runningBackgroundSuspended
            else { return issue(83) }
            pump(1.0)
            guard app.state == .runningBackground || app.state == .runningBackgroundSuspended
            else { return issue(83) }
            app.activate()
            guard app.wait(for:.runningForeground,timeout:12) else { return issue(83) }
            return collect(through:17,timeout:34)
        }
        // Allow defaults to flush without calling synchronize() or injecting a
        // stored value, then require a true process termination on this profile.
        pump(1.0)
        app.terminate()
        guard app.wait(for:.notRunning,timeout:10), launch(3) else { return issue(84) }
        return collect(through:25,timeout:48)
    }
}
#endif
