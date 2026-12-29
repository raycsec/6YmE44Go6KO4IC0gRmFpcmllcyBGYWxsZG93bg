struct PlateCase {
    let row:Int
    let owner,verb,key:String
    let manual:Bool
    let viewer,kind:String
    var target:String { owner+"-"+verb }
    init(_ row:Int,_ owner:String,_ verb:String,_ key:String,_ manual:Bool,_ viewer:String,_ kind:String) {
        self.row=row;self.owner=owner;self.verb=verb;self.key=key
        self.manual=manual;self.viewer=viewer;self.kind=kind
    }
}
let plateCases:[PlateCase] = [
    PlateCase(163,"about","text","aboutSheet",false,"about","toggleTwice"),
    PlateCase(164,"about","hide","aboutSheet",false,"about","conceal"),
    PlateCase(165,"about","retry","aboutSheet",false,"about","retryHere"),
    PlateCase(169,"guide","text","guideSheet",true,"guide","toggleTwice"),
    PlateCase(170,"guide","hide","guideSheet",true,"guide","conceal"),
    PlateCase(171,"guide","retry","guideSheet",true,"guide","retryHere"),
    PlateCase(173,"original-help","hide","deskHelp",true,"desktop","conceal"),
    PlateCase(175,"original-help","text","deskHelp",true,"desktop","toggleTwice"),
    PlateCase(195,"chronicle-tips","text","chronicleTips",true,"chronicle-tips","toggleTwice"),
    PlateCase(196,"chronicle-tips","hide","chronicleTips",true,"chronicle-tips","conceal"),
    PlateCase(197,"chronicle-tips","retry","chronicleTips",true,"chronicle-tips","retryHere"),
    PlateCase(202,"staff","text","staff09",true,"staff","toggleTwice"),
    PlateCase(203,"staff","hide","staff09",true,"staff","conceal"),
    PlateCase(204,"staff","retry","staff09",true,"staff","retryHere"),
    PlateCase(210,"credit","text","credit14",false,"credit","toggleTwice"),
    PlateCase(212,"credit","retry","credit14",false,"credit","retryHere"),
    PlateCase(325,"intro","text","intro01",false,"intro","toggleTwice"),
    PlateCase(326,"intro","hide","intro01",false,"intro","conceal"),
    PlateCase(327,"intro","retry","intro01",false,"intro","retryHere"),
    PlateCase(331,"staff-slide","text","staff10",false,"staff-slide","toggleTwice"),
    PlateCase(332,"staff-slide","hide","staff10",false,"staff-slide","conceal"),
    PlateCase(333,"staff-slide","retry","staff10",false,"staff-slide","retryHere"),
    PlateCase(337,"settings-speed","hide","speedSample1",false,"settings-speed","conceal"),
    PlateCase(338,"settings-speed","text","speedSample1",false,"settings-speed","toggleTwice"),
    PlateCase(340,"settings-speed","retry","speedSample1",false,"settings-speed","retryHere"),
    PlateCase(561,"guide","picture","guideSheet",true,"guide","restoreAndRetry"),
    PlateCase(562,"original-help","retry","deskHelp",true,"desktop","retryHere"),
    PlateCase(563,"original-help","picture","deskHelp",true,"desktop","restoreAndRetry"),
    PlateCase(565,"chronicle-tips","picture","chronicleTips",true,"chronicle-tips","restoreAndRetry"),
    PlateCase(567,"staff","picture","staff09",true,"staff","restoreAndRetry"),
    PlateCase(569,"about","picture","aboutSheet",false,"about","restoreAndRetry"),
    PlateCase(570,"about","inspect","aboutSheet",false,"about","inspectAndPan"),
    PlateCase(573,"credit","inspect","credit14",false,"credit","inspectAndPan"),
    PlateCase(575,"intro","picture","intro01",false,"intro","restoreAndRetry"),
    PlateCase(576,"intro","inspect","intro01",false,"intro","inspectAndPan"),
    PlateCase(578,"staff-slide","picture","staff10",false,"staff-slide","restoreAndRetry"),
    PlateCase(579,"staff-slide","inspect","staff10",false,"staff-slide","inspectAndPan"),
    PlateCase(581,"settings-speed","picture","speedSample1",false,"settings-speed","restoreAndRetry"),
    PlateCase(582,"settings-speed","inspect","speedSample1",false,"settings-speed","inspectAndPan"),
    PlateCase(870,"guide","original-export","guideSheet",true,"guide","originalWrite"),
    PlateCase(871,"original-help","original-export","deskHelp",true,"desktop","originalWrite"),
    PlateCase(872,"chronicle-tips","original-export","chronicleTips",true,"chronicle-tips","originalWrite"),
    PlateCase(873,"staff","original-export","staff09",true,"staff","originalWrite"),
    PlateCase(874,"about","original-export","aboutSheet",false,"about","originalWrite"),
    PlateCase(875,"credit","original-export","credit14",false,"credit","originalWrite"),
    PlateCase(876,"intro","original-export","intro01",false,"intro","originalWrite"),
    PlateCase(877,"staff-slide","original-export","staff10",false,"staff-slide","originalWrite"),
    PlateCase(904,"guide","source","guideSheet",true,"guide","sourceCycle"),
    PlateCase(905,"original-help","source","deskHelp",true,"desktop","sourceCycle"),
    PlateCase(906,"chronicle-tips","source","chronicleTips",true,"chronicle-tips","sourceCycle"),
    PlateCase(907,"staff","source","staff09",true,"staff","sourceCycle"),
    PlateCase(908,"about","source","aboutSheet",false,"about","sourceCycle"),
    PlateCase(909,"credit","source","credit14",false,"credit","sourceCycle"),
    PlateCase(910,"intro","source","intro01",false,"intro","sourceCycle"),
    PlateCase(911,"staff-slide","source","staff10",false,"staff-slide","sourceCycle"),
    PlateCase(958,"art-edition","picture","staff09",true,"art-edition","canvasRetry"),
    PlateCase(959,"art-edition","retry","staff09",true,"art-edition","retryHere"),
    PlateCase(960,"art-edition","hide","staff09",true,"art-edition","conceal"),
    PlateCase(961,"art-edition","text","staff09",true,"art-edition","toggleTwice"),
    PlateCase(962,"art-edition","export","staff09",true,"art-edition","cleanWrite"),
    PlateCase(963,"art-edition","original-export","staff09",true,"art-edition","originalWrite"),
    PlateCase(964,"art-edition","source","staff09",true,"art-edition","sourceCycle"),
]


#if canImport(XCTest) && os(iOS)
import XCTest
import UIKit
// Only numeric site codes leave the test target. No image names, labels or paths.
@MainActor private enum PL137 {
    static var seed:UInt64=0
    static var method=0,row=0,pass=0,fault=0,active=0
    static let controls=["text","hide","picture","retry","inspect","source","original-export","export","pan"]
    static let probes=["mounted","readySamePage","textHidden","textShown","railsGone","railsBack","failed","retryOnce","fullSize","larger","panned","readPending","retryAvailable","rawOnly","backToEdition","noLateChange","exactlyOneOriginal","exactlyOnePlain"]
    static func log(_ kind:Int,_ stage:Int){
        precondition(seed>0 && method>0)
        _=fflush(nil)
        let msg="PL137 \(seed) \(method) \(row) \(pass) \(fault) \(kind) \(stage)\n"
        FileHandle.standardOutput.write(Data(msg.utf8))
    }
    static func begin(_ owner:String){
        precondition(seed==0 && row==0 && active==0)
        method=1+(["about","guide","original-help","chronicle-tips","staff","credit","intro","staff-slide","settings-speed","art-edition"].firstIndex(of:owner)!)
        seed=UInt64.random(in:100000000000000...999999999999999)
        log(0,0)
    }
    static func enter(_ item:PlateCase,_ round:Int,_ scenario:PlateFault137){
        precondition(active==0 && row==0)
        row=item.row;pass=round
        switch scenario {
        case .ready:fault=1
        case .missingImageOnce:fault=2
        case .lazyOriginal:fault=3
        case .cleanMissing:fault=4
        }
        log(0,0)
    }
    static func hit(_ target:String,_ action:()->Void) {
        precondition(row>0 && active==0)
        active=1+(controls.firstIndex(of:target)!)
        log(active,1)
        action()
        log(active,2)
    }
    static func checked(_ q:PlateProbe137) {
        let k=10+(probes.firstIndex(of:String(describing:q))!)
        log(k,3)
        active=0
    }
    static func leave(){
        precondition(row>0 && active==0)
        log(0,8)
        row=0;pass=0;fault=0
    }
    static func done(){
        precondition(active==0 && row==0)
        log(0,9)
        method=0;seed=0
    }
}

enum PlateFault137 { case ready,missingImageOnce,lazyOriginal,cleanMissing }
enum PlateProbe137 {
    case mounted,readySamePage,textHidden,textShown,railsGone,railsBack
    case failed,retryOnce,fullSize,larger,panned,readPending,retryAvailable
    case rawOnly,backToEdition,noLateChange,exactlyOneOriginal,exactlyOnePlain
}
@MainActor protocol PlateFixture137:AnyObject {
    var app:XCUIApplication {get}
    // Must attest synthetic input and an isolated, disposable Photos library.
    func isolated(_ item:PlateCase) throws ->Bool
    // Mount a paused, single identified host. Preserve current origin across a probe.
    func open(_ item:PlateCase,mode:String,point:Int,pass:Int,fault:PlateFault137) throws
    func allowRead(fail:Bool) throws
    func observe(_ state:PlateProbe137,_ item:PlateCase) throws
    func keyboardO() throws
    func closeAndCheckParent(_ item:PlateCase) throws
    func abort()
}
@MainActor struct PlateActions137 {
    let fixture:PlateFixture137
    enum Stop:Error {case notIsolated,noExactTarget,wrongState,unregistered}
    private func only(_ id:String,hit:Bool=true) throws ->XCUIElement {
        var sweeps=0
        let end=Date().addingTimeInterval(10)
        while true {
            let found=fixture.app.descendants(matching:.any).matching(identifier:id).allElementsBoundByIndex
            if found.count==1,let item=found.first,item.exists,
               !hit || (item.isEnabled && item.isHittable) {return item}
            if hit && sweeps<5 && found.count==1 && !found[0].isHittable && found[0].isEnabled {
                let candidates=fixture.app.scrollViews.containing(.button,identifier:id).allElementsBoundByIndex
                if candidates.count==1 {
                    let bar=candidates[0],box=bar.frame,button=found[0].frame
                    if box.width>box.height {
                        if button.midX>box.midX {bar.swipeLeft()} else {bar.swipeRight()}
                    } else {
                        if button.midY>box.midY {bar.swipeUp()} else {bar.swipeDown()}
                    }
                    sweeps+=1
                }
            }
            if Date()>=end {throw Stop.noExactTarget}
            RunLoop.current.run(until:Date().addingTimeInterval(0.08))
        }
    }
    private func usable(_ e:XCUIElement)throws {
        guard e.exists,e.isHittable,e.isEnabled,!e.frame.isEmpty,!e.frame.isInfinite,
              !fixture.app.frame.intersection(e.frame).isEmpty else{throw Stop.noExactTarget}
    }
    private func write(_ p:PlateCase,raw:Bool)throws{
        let btn=try only(p.target)
        guard try fixture.isolated(p) else{throw Stop.notIsolated}
        try usable(btn)
        PL137.hit(p.verb){btn.tap()}
        try fixture.observe(raw ? .exactlyOneOriginal:.exactlyOnePlain,p)
    }
    private func canvas(_ p:PlateCase,drag:Bool,pass:Int)throws {
        if p.manual || drag {
            let sheet=try only(p.viewer+"-sheet",hit:false)
            let area=try only(p.viewer+"-original",hit:false)
            let visible=sheet.frame.intersection(area.frame).intersection(fixture.app.frame)
            guard visible.width>=40,visible.height>=40 else{throw Stop.noExactTarget}
            let point=fixture.app.coordinate(withNormalizedOffset:.zero)
            func local(_ x:CGFloat,_ y:CGFloat)->XCUICoordinate{
                point.withOffset(CGVector(dx:visible.minX+x*visible.width-fixture.app.frame.minX,
                                          dy:visible.minY+y*visible.height-fixture.app.frame.minY))
            }
            if drag {
                let a=local(0.68,0.76),b=local(0.32,0.24)
                PL137.hit("pan"){(pass==0 ? a:b).press(forDuration:0.1,thenDragTo:pass==0 ? b:a)}
            } else {
                try usable(sheet)
                PL137.hit("picture"){local(0.5,0.5).tap()}
            }
        } else {
            let target=try only(p.owner+"-picture")
            try usable(target)
            PL137.hit("picture"){target.tap()}
        }
    }
    private func step(_ p:PlateCase,mode:String,point:Int,pass:Int,fault:PlateFault137)throws {
        guard try fixture.isolated(p) else{throw Stop.notIsolated}
        try fixture.open(p,mode:mode,point:point,pass:pass,fault:fault)
        PL137.enter(p,pass,fault)
        try fixture.observe(.mounted,p)
        func tap(_ suffix:String)throws{
            let target=try only(p.owner+"-"+suffix)
            try usable(target)
            PL137.hit(suffix){target.tap()}
        }
        func observe(_ probe:PlateProbe137)throws{try fixture.observe(probe,p)}
        if fault == .missingImageOnce {
            try observe(.failed)
            try tap(p.verb)
            try observe(.retryOnce)
            try observe(.readySamePage)
        } else if fault == .cleanMissing {
            try observe(.rawOnly)
            if p.verb=="retry" {
                try tap("retry");try observe(.retryOnce);try observe(.readySamePage)
            } else {try write(p,raw:true)}
        } else {
            try observe(.readySamePage)
            switch p.verb {
            case "text":
                try tap("text");try observe(.textHidden)
                try tap("text");try observe(.textShown)
            case "hide","picture":
                if p.verb=="hide"{try tap("text");try observe(.textHidden)}
                try tap("hide");try observe(.railsGone)
                try canvas(p,drag:false,pass:pass);try observe(.railsBack)
                if p.verb=="hide"{try observe(.textHidden)}
            case "inspect":
                try tap("inspect");try observe(.larger)
                try canvas(p,drag:true,pass:pass);try observe(.panned)
                try tap("inspect");try observe(.fullSize)
            case "source":
                try tap("source");try observe(.readPending)
                guard try !only(p.owner+"-original-export",hit:false).isEnabled,
                      try !only(p.owner+"-text",hit:false).isEnabled else{throw Stop.wrongState}
                try tap("source");try fixture.allowRead(fail:false);try observe(.backToEdition)
                try tap("source");try observe(.readPending);try fixture.allowRead(fail:true)
                try observe(.retryAvailable);try tap("source");try fixture.allowRead(fail:false)
                try observe(.rawOnly);try tap("source");try observe(.backToEdition)
                // External physical O-key check remains pending.
            case "original-export":
                try tap("source");try observe(.rawOnly)
                try write(p,raw:true)
                try tap("source");try observe(.backToEdition)
            case "export":
                try tap("text");try observe(.textHidden);try write(p,raw:false)
            default:throw Stop.unregistered
            }
        }
        try observe(.noLateChange)
        try fixture.closeAndCheckParent(p)
        PL137.leave()
    }
    func run(_ row:Int,mode:String="both",point:Int=32)throws{
        let all=plateCases.filter{$0.row==row}
        guard all.count==1,let item=all.first,["zh","ja","both"].contains(mode),
              [16,24,32].contains(point) else{throw Stop.unregistered}
        let faults:[PlateFault137]
        switch item.kind {
        case "retryHere":faults=[.missingImageOnce,.cleanMissing]
        case "canvasRetry":faults=[.missingImageOnce]
        case "restoreAndRetry":faults=[.ready,.missingImageOnce]
        case "sourceCycle":faults=[.lazyOriginal]
        case "originalWrite":faults=[.ready,.cleanMissing]
        default:faults=[.ready]
        }
        do {
            for pass in 0...1 {
                for fault in faults {try step(item,mode:pass==0 ? mode:"zh",point:pass==0 ? point:16,pass:pass,fault:fault)}
            }
        } catch {fixture.abort();throw error}
    }
}

// The selected host is mounted directly. The fence and parent below belong to
// the local harness only. No title, game, archive or production parent is opened.
@MainActor final class AppleDriver137:PlateFixture137 {
    enum Stop:Error { case scope,wrongMode,timeout,stale,keyboardNeedsHardware }
    let app=XCUIApplication()
    let cases:[PlateCase]
    private var sessions:[String]=[]
    private var index=0
    private var currentID=""
    private var mounted=false
    private var last=""
    private var authorized=false
    init(_ owner:String)throws {
        cases=plateCases.filter{$0.owner==owner}
        let e=ProcessInfo.processInfo.environment
        guard !cases.isEmpty,let name=e["SIMULATOR_DEVICE_NAME"],name.hasPrefix("PhotoProbe-"),
              let id=UUID(uuidString:String(name.dropFirst(11))),name=="PhotoProbe-"+id.uuidString.lowercased(),
              let d=e["SIMULATOR_UDID"],UUID(uuidString:d) != nil else {throw Stop.scope}
        for item in cases {
            let parts:[String]
            switch item.verb {
            case "picture":parts=item.row==958 ? ["missingImageOnce"]:["ready","missingImageOnce"]
            case "retry":parts=["missingImageOnce","cleanMissing"]
            case "source":parts=["lazyOriginal"]
            case "original-export":parts=["ready","cleanMissing"]
            default:parts=["ready"]
            }
            for i in 0...1 {for part in parts {sessions.append("\(item.row)-\(i)-\(part)")}}
        }
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launchArguments=["-Plate137",owner,"-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
        app.launch()
        let first="plate137-open-"+sessions[0]
        try until { self.visible(first) && self.app.frame.width>self.app.frame.height }
        authorized=true
    }
    private func until(_ success:()->Bool)throws {
        let end=Date().addingTimeInterval(14)
        while true {
            guard !app.staticTexts["plate137-blocked"].exists else{throw Stop.scope}
            if success(){return}
            if Date()>end {throw Stop.timeout}
            RunLoop.current.run(until:Date().addingTimeInterval(0.075))
        }
    }
    private func visible(_ name:String)->Bool{
        let q=app.buttons.matching(identifier:name)
        return q.count==1 && q.firstMatch.isHittable
    }
    private func button(_ name:String)throws{
        try until {self.visible(name) && self.app.buttons[name].isEnabled}
        app.buttons[name].tap()
    }
    func isolated(_ item:PlateCase)throws->Bool {
        authorized && app.state == .runningForeground && index<sessions.count &&
        sessions[index].hasPrefix("\(item.row)-") && !app.staticTexts["plate137-blocked"].exists
    }
    func open(_ item:PlateCase,mode:String,point:Int,pass:Int,fault:PlateFault137)throws {
        guard mode==(pass==0 ? "both":"zh"),point==(pass==0 ? 32:16) else {throw Stop.wrongMode}
        let expected="\(item.row)-\(pass)-\(String(describing:fault))"
        guard !mounted,index<sessions.count,expected==sessions[index] else{throw Stop.scope}
        try button("plate137-open-"+expected)
        currentID=expected;mounted=true;last=""
    }
    func abort(){app.terminate()}
    func finish()throws {
        defer{app.terminate()}
        guard index==sessions.count,!mounted else{throw Stop.stale}
    }
    func allowRead(fail:Bool)throws {try button(fail ? "plate137-fail":"plate137-ok")}
    func keyboardO()throws {throw Stop.keyboardNeedsHardware}
    func closeAndCheckParent(_ item:PlateCase)throws {
        guard mounted,index<sessions.count,sessions[index]==currentID else {throw Stop.stale}
        try button("plate137-parent")
        mounted=false;index+=1
        let next=index<sessions.count ? sessions[index]:"done"
        try until {
            !self.app.staticTexts["plate137-state"].exists &&
            self.app.buttons.matching(identifier:"plate137-open-"+next).count==1
        }
    }
    private func wire()->String{
        let a=app.staticTexts.matching(identifier:"plate137-state")
        guard a.count==1 else{return ""}
        return a.firstMatch.value as? String ?? ""
    }
    func observe(_ q:PlateProbe137,_ item:PlateCase)throws{
        var count=0,previous=""
        try until {
            let string=self.wire()
            let outer=string.components(separatedBy:"|")
            guard outer.count==7,outer[0]==self.currentID,outer[4]=="0" else{return false}
            let bits=outer[1].components(separatedBy:",")
            let small=self.currentID.contains("-0-")
            guard bits.count==7,bits[0]==item.key,bits[5]==(small ? "both":"zh"),
                  bits[6]==(small ? "32":"16"),bits[1].count==11 else{return false}
            let f=bits[1].map{$0=="1"}
            let ready=f[0],failure=f[1],flat=f[2],rails=f[3],off=f[4],large=f[5],raw=f[6]
            let pending=f[7],lost=f[8],lettering=f[9],saving=f[10]
            let idle=ready && !saving && !pending && !failure
            let normal=idle && rails && !flat && !raw && !lost
            let pixel=outer[3],accepted=outer[2]=="1" && !saving
            let ok:Bool
            switch q{
            case .mounted:ok=true
            case .failed:ok=failure && !ready && bits[3]=="0"
            case .retryOnce:ok=normal && bits[3]=="1"
            case .readySamePage:ok=normal && !large && !off && lettering
            case .textHidden:ok=normal && off && !lettering && bits[2]=="p"
            case .textShown:ok=normal && !off && lettering && bits[2] != "p"
            case .railsGone:ok=idle && !rails && !lettering
            case .railsBack:ok=idle && rails
            case .larger:ok=normal && large
            case .fullSize:ok=normal && !large
            case .panned:ok=normal && large && outer[6]=="1"
            case .readPending:ok=ready && raw && pending && outer[5]=="1" && !saving
            case .backToEdition:ok=normal && !off && outer[5]=="0"
            case .retryAvailable:ok=idle && !raw && lost && outer[5]=="0"
            case .rawOnly:ok=idle && rails && (raw || flat) && bits[2]=="s"
            case .exactlyOneOriginal:ok=idle && (raw || flat) && accepted && pixel=="source"
            case .exactlyOnePlain:ok=normal && off && accepted && pixel=="plain"
            case .noLateChange:
                let expected=(item.verb=="export" || item.verb=="original-export") ? "1":"0"
                ok=idle && rails && string==self.last && outer[2]==expected
            }
            if ok && string==previous {count+=1}else{count=ok ? 1:0}
            previous=string
            if count>=(q == .noLateChange ? 4:2){self.last=string;PL137.checked(q);return true}
            return false
        }
    }
}

final class FairiesUITests:XCTestCase {
    @MainActor private func batch137(_ owner:String)throws{
        continueAfterFailure=false
        PL137.begin(owner)
        let env=try AppleDriver137(owner)
        let actions=PlateActions137(fixture:env)
        for item in env.cases {try actions.run(item.row)}
        try env.finish()
        PL137.done()
    }
    @MainActor func testPlate137About()throws{try batch137("about")}
    @MainActor func testPlate137Guide()throws{try batch137("guide")}
    @MainActor func testPlate137OriginalHelp()throws{try batch137("original-help")}
    @MainActor func testPlate137ChronicleTips()throws{try batch137("chronicle-tips")}
    @MainActor func testPlate137Staff()throws{try batch137("staff")}
    @MainActor func testPlate137Credit()throws{try batch137("credit")}
    @MainActor func testPlate137Intro()throws{try batch137("intro")}
    @MainActor func testPlate137StaffSlide()throws{try batch137("staff-slide")}
    @MainActor func testPlate137SettingsSpeed()throws{try batch137("settings-speed")}
    @MainActor func testPlate137ArtEdition()throws{try batch137("art-edition")}
}

#endif
