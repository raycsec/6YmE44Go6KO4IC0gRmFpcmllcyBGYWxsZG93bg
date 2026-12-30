#if os(iOS) && targetEnvironment(simulator)
import XCTest
import UIKit

private struct S13Box {
    let data:[Int]
    let frame,window:CGRect
    let along,down:CGVector
    init?(_ value:String?,shape:Int,window:CGRect) {
        guard let value, !value.isEmpty, value.utf8.count<200 else {return nil}
        let raw=value.split(separator:",",omittingEmptySubsequences:false)
        let numbers=raw.compactMap{Int($0)}
        guard raw.count==16,numbers.count==16,numbers.allSatisfy({(-100...1_000_000).contains($0)}) else {return nil}
        let a=numbers.map{CGFloat($0)/100}
        let x=CGVector(dx:a[12],dy:a[13]),y=CGVector(dx:a[14],dy:a[15])
        guard [x.dx,x.dy,y.dx,y.dy].allSatisfy({[-1.0,0,1.0].contains($0)}),
              x.dx*y.dy-x.dy*y.dx==1,
              abs(a[0]-window.width)<1,abs(a[1]-window.height)<1,
              a[2...5].allSatisfy({$0>=0}) else {return nil}
        let safe=CGRect(x:a[2],y:a[3],width:a[0]-a[2]-a[4],height:a[1]-a[3]-a[5])
        let r=CGRect(x:a[8],y:a[9],width:a[10],height:a[11])
        guard (1...4).contains(shape) else {return nil}
        let expected:(CGFloat,CGFloat) = shape<3 ? (a[6],a[7]):(shape==3 ? (364,364):(740,296))
        guard a[6]==CGFloat(expected.0),a[7]==CGFloat(expected.1),
              a[10]==abs(x.dx)*a[6]+abs(y.dx)*a[7],a[11]==abs(x.dy)*a[6]+abs(y.dy)*a[7],
              safe.width>0,safe.height>0,CGRect(origin:.zero,size:window.size).insetBy(dx:-0.5,dy:-0.5).contains(r),
              shape<3 ? (r.width>=safe.width-2 && r.height>=safe.height-2) : safe.insetBy(dx:-0.5,dy:-0.5).contains(r) else {return nil}
        guard window.minX.isFinite,window.minY.isFinite else {return nil}
        data=numbers+[Int((window.minX*100).rounded()),Int((window.minY*100).rounded())]
        self.window=window
        frame=r.intersection(safe).offsetBy(dx:window.minX,dy:window.minY)
        along=x;down=y
    }
    static func within(_ target:CGRect,_ area:CGRect)->Bool {
        !target.isEmpty && !area.isEmpty &&
        target.minX>=area.minX-0.6 && target.minY>=area.minY-0.6 &&
        target.maxX<=area.maxX+0.6 && target.maxY<=area.maxY+0.6
    }
    static func clear(_ a:CGRect,_ b:CGRect)->Bool {
        let overlap=a.intersection(b)
        return overlap.isEmpty || min(overlap.width,overlap.height)<=0.6
    }
    static func close(_ a:CGRect,_ b:CGRect)->Bool {
        !a.isEmpty && !b.isEmpty && abs(a.minX-b.minX)<=2 && abs(a.minY-b.minY)<=2 &&
        abs(a.width-b.width)<=2 && abs(a.height-b.height)<=2
    }
}

// App-window coordinates only. No render capture or text is emitted.
@MainActor private final class S13Pass {
    private enum Failure: Error { case unmet }
    private let app = XCUIApplication()
    private let token = UInt64.random(in:100000000000000...999999999999999)
    private let origin = ProcessInfo.processInfo.systemUptime
    private var visit = 0
    private var last = -1
    private var profiles = Set<String>()
    private var now: Double { ProcessInfo.processInfo.systemUptime }
    private func emit(_ step: Int, _ frame: CGRect, _ extra: Int = 0) {
        last = step
        let geometry = [frame.minX,frame.minY,frame.width,frame.height].map { Int(($0*100).rounded()) }
        let payload = ([visit,step,Int((now-origin)*1000),extra]+geometry).map(String.init).joined(separator:" ")
        FileHandle.standardOutput.write(Data("S13V \(token) \(payload)\n".utf8))
    }
    private func check(_ good:Bool, _ line:UInt = #line) throws {
        guard good else {
            XCTFail("S13-condition \(visit) \(last) \(line)",file:#filePath,line:line)
            throw Failure.unmet
        }
    }
    private func until(_ line:UInt = #line, seconds:Double = 18, _ match:()->Bool) throws {
        let deadline = now + seconds
        repeat {
            if match() {return}
            RunLoop.current.run(until:Date().addingTimeInterval(0.12))
        } while now < deadline
        try check(false,line)
    }
    private func items(_ id:String)->XCUIElementQuery {app.descendants(matching:.any).matching(identifier:id)}
    private func get(_ id:String)->XCUIElement {items(id).firstMatch}
    private func missing(_ id:String)->Bool {items(id).count == 0}
    private func has(_ id:String)->Bool {items(id).count == 1}
    private func live()->Bool {app.state == .runningForeground && app.alerts.count == 0 && app.keyboards.count == 0}
    private func box()->S13Box? {
        let windows = app.windows.containing(.any,identifier:"s13-geometry")
        guard windows.count == 1,has("s13-geometry") else {return nil}
        return S13Box(get("s13-geometry").value as? String,shape:visit,window:windows.firstMatch.frame)
    }
    private func ready(_ id:String, _ box:S13Box)->Bool {
        guard has(id) else {return false}
        let item = get(id)
        let r = item.frame
        return item.isEnabled && item.isHittable && min(r.width,r.height) >= 43.99 &&
               S13Box.within(r,box.frame)
    }
    private func reading()->Bool {
        let key = has("subtitle-text") ? "subtitle-text":"history"
        return has(key) && get(key).label == "晨风。" && has("next-line") &&
            get("next-line").label == "下页，晨风。" && missing("panel-done") && missing("menu-actions")
    }
    @discardableResult private func press(_ id:String, _ box:S13Box, _ step:Int) throws -> CGRect {
        try until {self.ready(id,box)}
        let target = get(id)
        let r = target.frame
        try check(live() && self.box()?.data == box.data && ready(id,box) && S13Box.close(target.frame,r))
        emit(step,r)
        target.tap()
        emit(step+1,r)
        return r
    }
    private func cycle(_ index:Int) throws {
        visit = index
        last = -1
        var profile = UUID().uuidString
        while !profiles.insert(String(profile.prefix(5))).inserted {profile=UUID().uuidString}
        app.launchArguments = ["-ClassicDemo","-R8Views","-Surface13","-SpeechLocalMandarin","NO",
                               "-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"] = profile
        app.launchEnvironment["S13_SHAPE"] = String(index)
        app.launch()
        defer {app.terminate()}
        var candidate:S13Box?
        try until(seconds:50) {
            guard self.live(),self.has("start"),let b = self.box() else {return false}
            let stable = b.data == candidate?.data
            candidate = b
            return stable
        }
        guard let b=candidate else {throw Failure.unmet}
        guard let short=Int(profile.prefix(5),radix:16) else {throw Failure.unmet}
        emit(0,b.window,short+1)
        emit(1,b.frame)
        try press("start",b,2)
        try until(seconds:35) {
            self.missing("start") && self.ready("expand-dock",b) && self.missing("reader-menu") &&
            self.missing("toggle-dialogue") && self.reading()
        }
        let first = get("expand-dock").frame
        try check(live() && box()?.data == b.data && ready("expand-dock",b) &&
                  S13Box.close(first,get("expand-dock").frame))
        // The real compact button is replaced by the menu button in the same slot.
        // Use one tap per actual target. No synthetic action or menu mutation.
        let start = now
        emit(4,first)
        get("expand-dock").tap()
        emit(5,first)
        try until(seconds:5) {
            self.missing("expand-dock") && self.ready("reader-menu",b) &&
            self.has("toggle-dialogue") && self.get("toggle-dialogue").isEnabled
        }
        let menu=get("reader-menu")
        let second=menu.frame
        try check(S13Box.close(first,second) && menu.isHittable && has("reader-menu") &&
                  app.state == .runningForeground && now-start < 6)
        emit(6,second)
        menu.tap()
        // The menu can only be opened by this slot while expanded. A fold
        // between lookup and tap cannot pass the following menu postcondition.
        emit(7,second)
        try until {self.missing("expand-dock") && self.missing("reader-menu") &&
                   self.has("menu-actions") && self.ready("menu-tab-1",b) &&
                   self.has("menu-tab-0") && self.get("menu-tab-0").isSelected}
        try press("menu-tab-1",b,8)
        try until {self.has("menu-tab-1") && self.get("menu-tab-1").isSelected &&
                   self.has("menu-saves") && self.missing("menu-history") && self.has("panel-done")}
        // The small square uses the real 568-point menu canvas. Scroll the
        // enclosing two-axis viewport, not its vertical command list.
        if !ready("panel-done",b) && b.frame.width < 568 {
            let outer = app.scrollViews.containing(.button,identifier:"menu-tab-1")
            try check(outer.count==1 && !outer.firstMatch.frame.intersection(b.frame).isEmpty)
            outer.firstMatch.swipeLeft()
        }
        try press("panel-done",b,10)
        try until {self.missing("menu-tab-1") && self.reading() && self.ready("expand-dock",b) &&
                   self.missing("reader-menu") && self.missing("toggle-dialogue")}
        let end=get("expand-dock").frame
        try check(S13Box.close(first,end) && live() && box()?.data == b.data)
        emit(12,end)
    }
    func run()throws {
        let before=XCUIDevice.shared.orientation
        defer {if before.isLandscape || before.isPortrait {XCUIDevice.shared.orientation=before}}
        XCUIDevice.shared.orientation = .landscapeLeft
        for sample in 1...4 {try cycle(sample)}
    }
}
final class Surface13Tests:XCTestCase {
    @MainActor func testStoryDockCycle() throws {
        continueAfterFailure = false
        try S13Pass().run()
    }
}
#endif
