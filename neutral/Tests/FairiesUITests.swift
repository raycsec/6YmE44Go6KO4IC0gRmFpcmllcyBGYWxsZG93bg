#if os(iOS) && targetEnvironment(simulator)
import XCTest
import UIKit

private struct S12Box {
    let data:[Int]
    let frame:CGRect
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
        let expected=[(224,132),(224,224),(568,132)][shape-1]
        guard a[6]==CGFloat(expected.0),a[7]==CGFloat(expected.1),
              a[10]==abs(x.dx)*a[6]+abs(y.dx)*a[7],a[11]==abs(x.dy)*a[6]+abs(y.dy)*a[7],
              safe.width>0,safe.height>0,safe.insetBy(dx:-0.5,dy:-0.5).contains(r) else {return nil}
        guard window.minX.isFinite,window.minY.isFinite else {return nil}
        data=numbers+[Int((window.minX*100).rounded()),Int((window.minY*100).rounded())]
        frame=r.offsetBy(dx:window.minX,dy:window.minY)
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

@MainActor private final class S12Scenario {
    private enum Stop:Error {case failed}
    let app=XCUIApplication()
    let sample:Int
    let nonce=UInt64.random(in:100000000000000...999999999999999)
    private var phase=0
    private var small=[Int]()
    init(_ n:Int){sample=n}
    func note(_ code:Int,_ values:[Int]) {
        let row=([sample,code]+values).map(String.init).joined(separator:" ")
        FileHandle.standardOutput.write(Data("SS12 \(nonce) \(row)\n".utf8))
    }
    func mark(_ code:Int,_ rect:CGRect,_ drags:Int=0) {
        phase=code
        note(code,[drags]+[rect.minX,rect.minY,rect.width,rect.height].map{Int(($0*100).rounded())})
    }
    func check(_ yes:Bool,_ line:UInt=#line)throws {
        if !yes {
            note(98,[phase,Int(line)])
            XCTFail("SS12-condition \(sample) \(phase) \(line)",file:#filePath,line:line)
            throw Stop.failed
        }
    }
    func wait(_ line:UInt=#line,seconds:Double=16,_ test:()->Bool)throws {
        let end=ProcessInfo.processInfo.systemUptime+seconds
        repeat {
            if test(){return}
            RunLoop.current.run(until:Date().addingTimeInterval(0.12))
        } while ProcessInfo.processInfo.systemUptime<end
        try check(false,line)
    }
    func q(_ id:String)->XCUIElementQuery {app.descendants(matching:.any).matching(identifier:id)}
    func get(_ id:String)->XCUIElement {q(id).firstMatch}
    func present(_ id:String)->Bool {q(id).count==1 && get(id).exists}
    func gone(_ id:String)->Bool {q(id).count==0}
    func live()->Bool {app.state == .runningForeground && app.alerts.count==0 && app.keyboards.count==0}
    func box()->S12Box? {
        let host=app.windows.containing(.any,identifier:"ss12-geometry")
        guard host.count==1,present("ss12-geometry") else {return nil}
        return S12Box(get("ss12-geometry").value as? String,shape:sample,window:host.firstMatch.frame)
    }
    func verify(_ box:S12Box,at code:Int)throws {
        try check(live() && self.box()?.data==box.data)
        phase=code
        note(code,box.data)
    }
    func visible(_ id:String,_ area:CGRect)->Bool {
        guard present(id) else {return false}
        let n=get(id)
        return n.isEnabled && n.isHittable && S12Box.within(n.frame,area)
    }
    // AX frames use the owning window. A coordinate's screenPoint may instead
    // use the display's fixed axes. Convert only that reading, never the gesture.
    private enum DisplayAxes:Int,CaseIterable {
        case direct=1,left,right
        func local(_ p:CGPoint,in frame:CGRect)->CGPoint {
            switch self {
            case .direct:return p
            case .left:return CGPoint(x:p.y,y:frame.height-p.x)
            case .right:return CGPoint(x:frame.width-p.y,y:p.x)
            }
        }
    }
    private var axes:DisplayAxes?
    func location(_ p:CGPoint)throws ->XCUICoordinate {
        let owners=app.windows.containing(.any,identifier:"ss12-geometry")
        try check(owners.count==1 && owners.firstMatch.exists)
        let owner=owners.firstMatch
        let screen=owner.frame
        try check(screen.width.isFinite && screen.height.isFinite && screen.width>0 && screen.height>0)
        try check(screen.contains(p) && app.frame.contains(p))
        func fits(_ a:CGPoint,_ b:CGPoint)->Bool {
            abs(a.x-b.x)<1 && abs(a.y-b.y)<1
        }
        if axes==nil {
            var candidates:[DisplayAxes]=screen.origin == .zero && screen.width>screen.height
                ? DisplayAxes.allCases:[.direct]
            for v in [CGVector(dx:0.25,dy:0.25),CGVector(dx:0.75,dy:0.25),CGVector(dx:0.25,dy:0.75)] {
                let readout=owner.coordinate(withNormalizedOffset:v).screenPoint
                let local=CGPoint(x:screen.minX+v.dx*screen.width,y:screen.minY+v.dy*screen.height)
                candidates.removeAll{!fits($0.local(readout,in:screen),local)}
            }
            try check(candidates.count==1)
            axes=candidates.first
        }
        guard let axes else {throw Stop.failed}
        let ratio=CGVector(dx:(p.x-screen.minX)/screen.width,dy:(p.y-screen.minY)/screen.height)
        let point=owner.coordinate(withNormalizedOffset:ratio)
        let actual=axes.local(point.screenPoint,in:screen)
        try check(fits(actual,p) && screen==owner.frame)
        if !reportedAxes {
            FileHandle.standardOutput.write(Data("SSAX \(nonce) \(sample) \(axes.rawValue)\n".utf8))
            reportedAxes=true
        }
        return point
    }
    private var reportedAxes=false
    func tap(_ id:String,_ area:CGRect,_ code:Int,_ box:S12Box)throws {
        try check(live() && self.box()?.data==box.data && visible(id,area))
        let rect=get(id).frame
        try check(S12Box.within(rect,box.frame))
        if min(rect.width,rect.height)<43.99 {small.append(code)}
        let center=try location(CGPoint(x:rect.midX,y:rect.midY))
        try check(visible(id,area) && S12Box.close(get(id).frame,rect))
        mark(code,rect)
        center.tap()
    }
    func drag(_ rail:CGRect,_ axis:CGVector,_ direction:CGFloat,_ box:S12Box,precise:Bool=false)throws {
        try check(S12Box.within(rail,box.frame) && live() && self.box()?.data==box.data)
        let length=axis.dx==0 ? rail.height:rail.width
        let step=min(length*0.36,precise ? 13:length)*direction
        let a=try location(CGPoint(x:rail.midX+axis.dx*step,y:rail.midY+axis.dy*step))
        let b=try location(CGPoint(x:rail.midX-axis.dx*step,y:rail.midY-axis.dy*step))
        a.press(forDuration:0.08,thenDragTo:b,withVelocity:.slow,thenHoldForDuration:0.30)
        RunLoop.current.run(until:Date().addingTimeInterval(0.18))
    }
    func seek(_ id:String,_ rail:CGRect,_ axis:CGVector,_ direction:CGFloat,_ box:S12Box,
              _ code:Int,align:CGRect?=nil,_ invariant:()->Bool)throws ->CGRect {
        let tracked=code==13 ? "start":code==17 ? "chapters":code==25 ? "reader-menu":""
        let origin=tracked.isEmpty ? CGRect.zero:get(tracked).frame
        for index in 0...16 {
            let preserved=invariant()
            if !preserved && code==13 {
                try check(gone("panel-done"))
                try check(gone("reader-menu"))
            }
            try check(preserved)
            if visible(id,rail),align.map({S12Box.close(get(id).frame,$0)}) ?? true {
                let rect=get(id).frame
                try check(index>0 && S12Box.within(rect,rail))
                if !tracked.isEmpty && !gone(tracked) {
                    let r=get(tracked).frame
                    let travel=(origin.midX-r.midX)*axis.dx+(origin.midY-r.midY)*axis.dy
                    try check(travel*direction>15)
                }
                mark(code,rect,index)
                return rect
            }
            if index==16 {break}
            try drag(rail,axis,direction,box,precise:id=="toggle-dialogue" && sample != 2)
        }
        try check(present(id))
        try check(get(id).isEnabled)
        try check(get(id).isHittable)
        try check(S12Box.within(get(id).frame,rail))
        try check(false)
        throw Stop.failed
    }
    func titleRail(_ box:S12Box,_ anchor:String="start")throws -> CGRect {
        let rails=app.scrollViews.containing(.button,identifier:anchor)
        try wait {rails.count==1 && !rails.firstMatch.frame.isEmpty}
        let r=rails.firstMatch.frame
        try check(S12Box.within(r,box.frame) && min(r.width,r.height)>=44)
        return r
    }
    func title(_ box:S12Box)throws {
        let rail=try titleRail(box)
        let axis=sample==3 ? box.down:box.along
        try wait {self.visible("start",rail)}
        try check(gone("chapters") || !get("chapters").isHittable)
        let start=get("start").frame
        mark(11,rail);mark(12,start)
        let last=try seek("chapters",rail,axis,1,box,13){ self.gone("panel-done") && self.gone("reader-menu") }
        try check((gone("start") || !get("start").isHittable) && S12Box.within(last,rail))
        try tap("chapters",rail,14,box)
        try wait {self.gone("start") && self.visible("panel-done",box.frame) && self.present("album")}
        try tap("panel-done",box.frame,15,box)
        try wait {self.gone("panel-done") && (self.present("start") || self.present("chapters"))}
        let returned=try titleRail(box,present("start") ? "start":"chapters")
        try check(S12Box.close(rail,returned))
        // A remounted view may reset to the first group. Reach the far end
        // again so the return always needs a measured reverse gesture.
        if !visible("chapters",returned) {
            _=try seek("chapters",returned,axis,1,box,16){ self.gone("panel-done") }
        }
        try check((gone("start") || !get("start").isHittable) && S12Box.close(get("chapters").frame,last))
        let before=try seek("start",returned,axis,-1,box,17,align:start){self.gone("panel-done")}
        try check(S12Box.close(start,before) && (gone("chapters") || !get("chapters").isHittable))
        try tap("start",returned,18,box)
    }
    func bodyVisible()->Bool {
        present("history") && get("history").label=="晨风。" && present("speaker-history") && gone("restore-dialogue")
    }
    func read(_ box:S12Box)throws {
        try wait(seconds:36) {self.gone("start") && self.present("reader-scroll-tools") && self.bodyVisible()}
        try verify(box,at:20)
        let axis=sample==2 ? box.along:box.down
        let rail=get("reader-scroll-tools").frame
        let words=get("history").frame
        let name=get("speaker-history").frame
        try check(S12Box.within(rail,box.frame) && S12Box.within(words,box.frame) && S12Box.within(name,box.frame))
        try check(S12Box.clear(rail,words) && S12Box.clear(rail,name) && S12Box.clear(words,name))
        try check(visible("reader-menu",rail) && !visible("hide",rail) && visible("history",box.frame))
        let first=get("reader-menu").frame
        mark(21,rail);mark(22,words);mark(23,name);mark(24,first)
        let bottom=try seek("hide",rail,axis,1,box,25){self.bodyVisible() && self.gone("panel-done")}
        try check(!visible("reader-menu",rail))
        try tap("hide",rail,26,box)
        try wait {self.gone("reader-scroll-tools") && self.gone("history") && self.gone("hide") &&
            self.visible("scene-surface",box.frame) && self.get("scene-surface").label=="显示界面"}
        try tap("scene-surface",box.frame,27,box)
        try wait {self.bodyVisible() && self.present("reader-scroll-tools")}
        try check(S12Box.close(get("reader-scroll-tools").frame,rail) && S12Box.close(get("history").frame,words))
        if !visible("hide",rail) {
            _=try seek("hide",rail,axis,1,box,28,align:bottom){self.bodyVisible() && self.gone("panel-done")}
        }
        try check(S12Box.close(get("hide").frame,bottom))
        if !visible("toggle-dialogue",rail) {
            _=try seek("toggle-dialogue",rail,axis,-1,box,29){self.bodyVisible() && self.gone("panel-done")}
        }
        let label=get("toggle-dialogue").label
        try check(!label.isEmpty)
        try tap("toggle-dialogue",rail,30,box)
        try wait {self.gone("history") && self.gone("speaker-history") && self.visible("restore-dialogue",box.frame) &&
            self.visible("toggle-dialogue",rail) && self.get("toggle-dialogue").label != label}
        try tap("toggle-dialogue",rail,31,box)
        try wait {self.bodyVisible() && self.get("toggle-dialogue").label==label}
        try check(!visible("reader-menu",rail))
        let back=try seek("reader-menu",rail,axis,-1,box,32,align:first){self.bodyVisible() && self.gone("panel-done")}
        try check(S12Box.close(first,back) && S12Box.close(get("history").frame,words) && !visible("hide",rail))
        try tap("history",box.frame,33,box)
        try wait {self.gone("reader-menu") && self.gone("history") && self.present("panel-done")}
        // History uses the production 568 pt scroll canvas, even in a short
        // viewport. Its own vertical transcript must never be dragged instead.
        let hosts=app.scrollViews.containing(.button,identifier:"panel-done")
        try wait {hosts.count==1 && !hosts.firstMatch.frame.isEmpty}
        let history=hosts.firstMatch.frame.intersection(box.frame)
        mark(34,history)
        if !visible("panel-done",history) {
            _=try seek("panel-done",history,box.along,1,box,35){self.gone("reader-menu") && self.gone("history")}
        }
        try tap("panel-done",history,36,box)
        try wait {self.gone("panel-done") && self.bodyVisible() && self.visible("reader-menu",rail)}
        try check(S12Box.close(first,get("reader-menu").frame) && S12Box.close(words,get("history").frame))
        try verify(box,at:40)
        try check(small.isEmpty)
        note(41,[1])
    }
    func run()throws {
        let old=XCUIDevice.shared.orientation
        defer {
            app.terminate()
            if old.isPortrait || old.isLandscape {XCUIDevice.shared.orientation=old}
        }
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launchArguments=["-ClassicDemo","-R8Views","-ShortScreen12","-SpeechLocalMandarin","NO",
            "-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"]=UUID().uuidString
        app.launchEnvironment["S12_SHAPE"]=String(sample)
        app.launch()
        var initial:S12Box?
        try wait(seconds:42) {
            guard self.live(),self.present("start"),let frame=self.box() else {return false}
            let stable=frame.data==initial?.data
            initial=frame
            return stable
        }
        guard let initial else {throw Stop.failed}
        try verify(initial,at:10)
        try title(initial)
        try read(initial)
    }
}
final class ShortScreen12Tests:XCTestCase {
    @MainActor func testShortDockReturns()throws {continueAfterFailure=false;try S12Scenario(1).run()}
    @MainActor func testSquareDockReturns()throws {continueAfterFailure=false;try S12Scenario(2).run()}
    @MainActor func testWideDockReturns()throws {continueAfterFailure=false;try S12Scenario(3).run()}
}
#endif
