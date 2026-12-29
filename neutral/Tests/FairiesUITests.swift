import XCTest
import UIKit

@MainActor private final class NoteProbe {
    let app=XCUIApplication()
    let part:Int
    let nonce=UInt64.random(in:100000000000000...999999999999999)
    var saved=0
    var page:String {part==1 ? "credit10":(part==2 ? "credit14":"guideSheet")}
    var prefix:String {part==3 ? "guide-":"credit-"}
    enum Problem:Error {case unavailable,layout,replay}
    init(_ part:Int)throws {
        self.part=part
        let e=ProcessInfo.processInfo.environment
        guard let d=e["SIMULATOR_UDID"],UUID(uuidString:d) != nil,
              let name=e["SIMULATOR_DEVICE_NAME"],name.hasPrefix("PhotoProbe-"),
              let uuid=UUID(uuidString:String(name.dropFirst(11))),
              name=="PhotoProbe-"+uuid.uuidString.lowercased() else {throw Problem.unavailable}
    }
    private var step=0
    private var reported=Set<Int>()
    private var stateNodes:XCUIElementQuery {app.descendants(matching:.any).matching(identifier:"notes-state")}
    @discardableResult private func report(_ code:Int)->Bool {
        if reported.insert(code).inserted {
            let line="N3 \(part) \(step) \(code) \(app.state.rawValue)\n"
            FileHandle.standardOutput.write(Data(line.utf8))
        }
        return false
    }
    func mark(_ n:Int,_ p:Int) {
        if p==1 {step=n; reported.removeAll()}
        let text="NT310 \(nonce) \(part) \(n) 0 0 \(n) \(p)\n"
        FileHandle.standardOutput.write(Data(text.utf8))
    }
    func waitFor(_ condition:()->Bool)throws {
        let end=Date().addingTimeInterval(70)
        repeat {
            if app.state == .runningForeground {
                guard !app.staticTexts["notes-blocked"].exists else{report(2);throw Problem.unavailable}
                if condition(){return}
            } else {
                report(1)
                if app.state == .notRunning {throw Problem.unavailable}
            }
            RunLoop.current.run(until:Date().addingTimeInterval(0.12))
        } while Date()<end
        throw Problem.replay
    }
    private func button(_ key:String)throws->XCUIElement {
        let end=Date().addingTimeInterval(16)
        var sweep=0
        repeat {
            let query=app.buttons.matching(identifier:key)
            if query.count>1 {throw Problem.layout}
            let found=query.firstMatch
            let pane=app.scrollViews.containing(.button,identifier:key).firstMatch
            if found.exists,found.isEnabled,found.isHittable {
                let f=found.frame
                var box=app.frame
                if pane.exists {box=box.intersection(pane.frame)}
                let visible=f.intersection(box)
                if min(visible.width,visible.height)>=43.99 && box.insetBy(dx:-0.51,dy:-0.51).contains(f){return found}
            }
            if pane.exists && sweep<32 {
                let f=pane.frame
                guard f.width>=40,f.height>=40 else{throw Problem.layout}
                let vertical=f.height>f.width
                let forward = !found.exists || (vertical ? found.frame.midY>f.midY:found.frame.midX>f.midX)
                func spot(_ p:CGFloat)->XCUICoordinate {
                    pane.coordinate(withNormalizedOffset:CGVector(dx:vertical ? 0.51:p,dy:vertical ? p:0.51))
                }
                spot(forward ? 0.74:0.26).press(forDuration:0.10,thenDragTo:spot(forward ? 0.32:0.68))
                sweep+=1
            }
            RunLoop.current.run(until:Date().addingTimeInterval(0.12))
        } while Date()<end
        throw Problem.layout
    }

    func enter(_ n:Int,_ key:String,_ check:()throws->Void)throws {
        let e=try button(key)
        guard e.isHittable,e.isEnabled,app.state == .runningForeground else{throw Problem.layout}
        mark(n,1)
        e.tap()
        mark(n,2)
        try check()
        mark(n,3)
    }
    private func status(_ lang:String,_ hidden:Bool,_ manualOriginal:Bool)->Bool {
        let nodes=stateNodes
        let node=nodes.firstMatch
        guard node.exists else {
            return report(app.buttons["notes-enter"].exists ? 3:(app.buttons["notes-mode-0"].exists ? 4:5))
        }
        guard nodes.count==1 else{return report(6)}
        guard let snapshot=try? node.snapshot(), let raw=snapshot.value as? String else{return report(7)}
        let fields=raw.components(separatedBy:"|")
        guard fields.count==4,fields[0]==String(part) else{return report(8)}
        guard fields[2]==String(saved) else{return report(9)}
        guard fields[3]=="0" else{return report(10)}
        let bits=fields[1].components(separatedBy:",")
        guard bits.count==7,bits[0]==page,bits[5]==lang,bits[6]==(lang=="both" ? "32":"16"),
              bits[3]=="0",bits[1].count==11,bits[1].allSatisfy({$0=="1" || $0=="0"}) else{return report(11)}
        let flags=bits[1].map{$0=="1"}
        let expected=[true,false,false,true,hidden,false,manualOriginal,false,false,!hidden && !manualOriginal,false]
        let mode=(manualOriginal || lang=="ja") ? "s":(hidden && part==1 ? "p":"b")
        guard flags==expected,bits[2]==mode else{return report(flags[1] ? 13:(!flags[0] ? 12:14))}
        let button=app.buttons[prefix+(manualOriginal ? "original-export":"export")]
        guard button.exists && button.isEnabled && app.buttons[prefix+"text"].exists
            && app.buttons[prefix+"text"].isEnabled == !manualOriginal else{return report(15)}
        report(16)
        return true
    }
    func stable(_ lang:String="both",_ hidden:Bool=false,_ source:Bool=false)throws {
        var count=0
        try waitFor {
            count=self.status(lang,hidden,source) ? count+1:0
            return count>=2
        }
    }
    private func pixels()throws->Data {
        let nodes=app.descendants(matching:.any).matching(identifier:prefix+"picture")
        guard nodes.count==1 else {throw Problem.layout}
        let view=nodes.firstMatch
        let area=view.frame.intersection(app.frame)
        guard area.width>60,area.height>35 else {throw Problem.layout}
        let image=view.screenshot().pngRepresentation
        guard image.count>128 else{throw Problem.layout}
        return image
    }
    private func save(_ n:Int,_ lang:String="both",_ hidden:Bool=false,_ source:Bool=false)throws {
        try stable(lang,hidden,source)
        try enter(n,prefix+(source ? "original-export":"export")) {
            self.saved+=1
            try self.stable(lang,hidden,source)
        }
    }
    func run()throws {
        defer {app.terminate()}
        XCUIDevice.shared.orientation=part==2 ? .landscapeRight:.landscapeLeft
        app.launchArguments=["-Notes1310",String(part),"-SpeechLocalMandarin","NO","-UITestDemo",
                             "-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"]=UUID().uuidString
        app.launch()
        try waitFor {self.app.frame.width>self.app.frame.height && self.app.buttons["notes-enter"].exists}
        try enter(1,"notes-enter"){try self.stable()}
        let both=try pixels()
        try save(2)
        try enter(3,"notes-mode-1"){try self.stable("zh")}
        let one=try pixels()
        try save(4,"zh")
        try enter(5,"notes-mode-2"){try self.stable("ja")}
        let raw=try pixels()
        try save(6,"ja")
        try enter(7,"notes-mode-0"){try self.stable()}
        try enter(8,prefix+"text"){try self.stable("both",true)}
        let clean=try pixels()
        guard Set([both,one,raw,clean]).count==4 else{throw Problem.replay}
        try save(9,"both",true)
        try enter(10,prefix+"source"){try self.stable("both",true,true)}
        try save(11,"both",true,true)
        try enter(12,prefix+"source"){try self.stable("both",true)}
        try enter(13,prefix+"text"){try self.stable()}
        try enter(14,"notes-exit") {
            try self.waitFor {
                self.app.staticTexts["notes-parent"].exists && self.stateNodes.count==0
            }
        }
        guard saved==5 else{throw Problem.replay}
        mark(0,9)
    }
}

final class FairiesUITests:XCTestCase {
    @MainActor private func notes(_ n:Int)throws {
        continueAfterFailure=false
        try NoteProbe(n).run()
    }
    @MainActor func testNotes1310Boundary()throws {try notes(1)}
    @MainActor func testNotes1310Foot()throws {try notes(2)}
    @MainActor func testNotes1310Guide()throws {try notes(3)}
}
