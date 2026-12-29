import UIKit
import XCTest
final class FairiesUITests:XCTestCase {
    static func catalogMargin(_ bounds:CGRect,_ sheet:CGRect)->CGRect? {
        let visible=sheet.intersection(bounds)
        guard !visible.isEmpty else {return nil}
        let candidates=[
            CGRect(x:bounds.minX,y:bounds.minY,width:visible.minX-bounds.minX,height:bounds.height),
            CGRect(x:visible.maxX,y:bounds.minY,width:bounds.maxX-visible.maxX,height:bounds.height),
            CGRect(x:bounds.minX,y:bounds.minY,width:bounds.width,height:visible.minY-bounds.minY),
            CGRect(x:bounds.minX,y:visible.maxY,width:bounds.width,height:bounds.maxY-visible.maxY)]
        guard let gap=candidates.max(by:{ min($0.width,$0.height)<min($1.width,$1.height) }),
              min(gap.width,gap.height)>=44, gap.intersection(sheet).isEmpty else {return nil}
        return gap
    }
}

@MainActor private final class AlbumProbe137 {
    enum Failure:Error {case setup,scope,geometry,timeout,unexpected}
    let app=XCUIApplication()
    let book:Int,pass:Int
    let rows:[(Int,String,Bool)]
    let nonce:UInt64
    var pos=0
    var writes=0
    var opens=0
    init(_ book:Int,_ pass:Int,_ seed:UInt64)throws{
        let groups:[[(Int,String,Bool)]]=[[(914,"aboutSheet",true),(921,"credit2",false),(922,"credit3",true),(923,"credit4",false),(924,"credit5",false),(925,"credit6",false),(926,"credit7",false),(927,"credit8",true),(928,"credit9",false),(916,"credit10",false),(917,"credit11",false),(918,"credit12",true),(919,"credit13",false),(920,"credit14",true),(929,"deskHelp",false),(931,"splash1",false),(932,"splash2",false),(933,"splash3",false),(948,"staffMenuPage_0",true),(949,"staffMenuPage_1",false),(950,"staffMenuPage_2",true),(951,"staffMenuPage_3",false),(952,"staffMenuPage_4",true),(953,"staffMenuPage_5",false),(954,"staffMenuPage_6",false)],
[(914,"aboutSheet",false),(921,"credit2",true),(922,"credit3",false),(924,"credit5",false),(925,"credit6",true),(927,"credit8",false),(916,"credit10",true),(917,"credit11",false),(918,"credit12",false),(919,"credit13",true),(920,"credit14",false),(929,"deskHelp",true),(931,"splash1",false),(932,"splash2",false),(933,"splash3",false),(948,"staffMenuPage_0",false),(949,"staffMenuPage_1",true),(950,"staffMenuPage_2",false),(951,"staffMenuPage_3",true),(952,"staffMenuPage_4",false),(953,"staffMenuPage_5",false),(954,"staffMenuPage_6",true)],
[(923,"credit4",true),(924,"credit5",true),(925,"credit6",false),(926,"credit7",true),(927,"credit8",false),(928,"credit9",true),(916,"credit10",false),(917,"credit11",true),(918,"credit12",false),(919,"credit13",false),(929,"deskHelp",false),(930,"guideSheet",true),(931,"splash1",false),(932,"splash2",false),(933,"splash3",false),(948,"staffMenuPage_0",false),(949,"staffMenuPage_1",false),(950,"staffMenuPage_2",false),(951,"staffMenuPage_3",false),(953,"staffMenuPage_5",true),(954,"staffMenuPage_6",false)],
[(915,"chronicleTips",true),(931,"splash1",true),(932,"splash2",true),(933,"splash3",true),(934,"staff01",true),(935,"staff02",true),(936,"staff03",true),(937,"staff04",true),(938,"staff05",true),(939,"staff06",true),(940,"staff07",true),(941,"staff08",true),(942,"staff09",true),(943,"staff10",true),(944,"staff11",true),(945,"staff12",true),(946,"staff13",true),(947,"staff14",true)],
[(914,"aboutSheet",true)],
[]]
        self.book=book;self.pass=pass;self.nonce=seed;rows=groups[book-1]
        let env=ProcessInfo.processInfo.environment
        guard let d=env["SIMULATOR_UDID"],UUID(uuidString:d) != nil,
              let name=env["SIMULATOR_DEVICE_NAME"],name.hasPrefix("PhotoProbe-"),
              let id=UUID(uuidString:String(name.dropFirst(11))),name=="PhotoProbe-"+id.uuidString.lowercased()
        else {throw Failure.setup}
    }
    private func find(_ key:String)->XCUIElement? {
        let q=app.descendants(matching:.any).matching(identifier:key)
        guard q.count==1 else{return nil}
        return q.firstMatch
    }
    private func until(_ seconds:TimeInterval=12,_ predicate:()->Bool)throws {
        let end=Date().addingTimeInterval(seconds)
        repeat {
            guard !app.staticTexts["albums137-blocked"].exists else{throw Failure.setup}
            if predicate(){return}
            RunLoop.current.run(until:Date().addingTimeInterval(0.10))
        } while Date()<end
        throw Failure.timeout
    }
    private func state()->[String] {
        guard let s=app.staticTexts["albums137-state"].value as? String else{return []}
        let fields=s.components(separatedBy:"|")
        return fields.count==6 && fields[0]==String(book) && fields[1]==String(pass) ? fields:[]
    }
    private func button(_ key:String)throws->XCUIElement {
        let end=Date().addingTimeInterval(16)
        var sweep=0
        repeat {
            let query=app.buttons.matching(identifier:key)
            if query.count>1 {throw Failure.scope}
            let found=query.firstMatch
            let grid=key.hasPrefix("art-entry-")
            let pane=grid ? app.scrollViews["albums137-grid"] : app.scrollViews.containing(.button,identifier:key).firstMatch
            if found.exists,found.isEnabled,found.isHittable {
                let f=found.frame
                var box=app.frame
                if pane.exists {box=box.intersection(pane.frame)}
                let visible=f.intersection(box)
                if min(visible.width,visible.height)>=43.99 && box.insetBy(dx:-0.51,dy:-0.51).contains(f){return found}
            }
            if pane.exists && sweep<32 {
                let f=pane.frame
                guard f.width>=40,f.height>=40 else{throw Failure.geometry}
                let vertical=grid || key=="art-collection" || f.height>f.width
                let forward = !found.exists || (vertical ? found.frame.midY>f.midY:found.frame.midX>f.midX)
                func spot(_ p:CGFloat)->XCUICoordinate {
                    pane.coordinate(withNormalizedOffset:CGVector(dx:vertical ? 0.51:p,dy:vertical ? p:0.51))
                }
                spot(forward ? 0.74:0.26).press(forDuration:0.10,thenDragTo:spot(forward ? 0.32:0.68))
                sweep+=1
            }
            RunLoop.current.run(until:Date().addingTimeInterval(0.12))
        } while Date()<end
        throw Failure.geometry
    }
    private func press(_ key:String)throws{
        let e=try button(key)
        guard e.isEnabled,e.isHittable,app.state == .runningForeground else{throw Failure.scope}
        e.tap()
    }
    private func mark(_ row:Int,_ kind:Int,_ phase:Int) {
        _=fflush(nil)
        let line="AL137 \(nonce) \(book) \(row) \(pass) 0 \(kind) \(phase)\n"
        FileHandle.standardOutput.write(Data(line.utf8))
    }
    private func step(_ row:Int,_ move:()throws->Void,_ check:()throws->Void)throws{
        pos+=1
        let kind=[913:2,955:3,956:4,957:5,965:6,966:7][row] ?? 1
        mark(row,kind,1);try move();mark(row,kind,2);try check();mark(row,kind+9,3)
    }
    private func zoom()->Int {
        guard let value=find("art-edition-sheet")?.value as? String,value.hasSuffix("%") else{return -1}
        return Int(value.dropLast()) ?? -1
    }
    private func ready(_ n:Int,_ mode:String="b",rails:Bool=true,fit:Bool=true)throws{
        try until {
            let x=self.state()
            guard x.count==6,x[3]==String(self.writes),x[5]=="0" else{return false}
            let p=x[2].components(separatedBy:",")
            guard p.count==7,p[0]==self.rows[n].1,p[2]==mode,p[5]==(self.pass==0 ? "both":"zh"),
                  p[6]==(self.pass==0 ? "32":"16") else{return false}
            let b=p[1].map{$0=="1"}
            guard b.count==11,b[0],!b[1],!b[2],b[3]==rails,!b[7],!b[8],!b[10],b[6]==(mode=="s") else{return false}
            let z=self.zoom()
            if fit ? z != 100:z<=120 {return false}
            if !rails {
                return self.app.buttons["media-restore-controls"].exists && !self.app.buttons["art-index"].exists
            }
            let prior=self.app.buttons["art-previous"],next=self.app.buttons["art-next"]
            let output=mode=="s" ? "art-edition-original-export":"art-edition-export"
            return prior.exists && next.exists && prior.isEnabled==(n>0) && next.isEnabled==(n+1<self.rows.count)
                && self.app.buttons[output].exists && self.app.buttons[output].isEnabled
                && !self.app.buttons["art-done"].exists && self.app.buttons["art-index"].exists
        }
    }
    private func save(_ n:Int,_ mode:String)throws{
        try ready(n,mode)
        mark(965,8,1)
        try press(mode=="s" ? "art-edition-original-export":"art-edition-export")
        mark(965,8,2)
        writes+=1
        try until(60) {
            let fields=self.state()
            return fields.count==6 && fields[3]==String(self.writes) && fields[5]=="0"
        }
        try ready(n,mode)
        mark(965,17,3)
    }
    private func sheet()throws{
        let stateBefore=state()
        guard stateBefore.count==6,let pane=find("art-edition-original"),let target=find("art-edition-sheet"),
              let before=Int(stateBefore[4]),target.isHittable,zoom()==100 else{throw Failure.scope}
        try step(965,{
            target.pinch(withScale:2.6,velocity:1.8)
            try self.ready(0,fit:false)
            let visible=target.frame.intersection(pane.frame).intersection(self.app.frame)
            guard min(visible.width,visible.height)>60 else{throw Failure.geometry}
            let origin=self.app.coordinate(withNormalizedOffset:.zero)
            func p(_ t:CGFloat)->XCUICoordinate {
                origin.withOffset(CGVector(dx:visible.minX+t*visible.width-self.app.frame.minX,
                                            dy:visible.minY+t*visible.height-self.app.frame.minY))
            }
            p(self.pass==0 ? 0.72:0.28).press(forDuration:0.10,thenDragTo:p(self.pass==0 ? 0.28:0.72))
            try self.until {
                let f=self.state()
                return f.count==6 && (Int(f[4]) ?? -1)>before
            }
            try self.ready(0,fit:false)
            target.doubleTap()
        },{try self.ready(0)})
        try press("art-edition-hide")
        try ready(0,"p",rails:false)
        guard let edge=find("media-restore-controls"),edge.isEnabled,let page=find("art-edition-original"),
              let area=FairiesUITests.catalogMargin(edge.frame.intersection(app.frame),page.frame) else{
            throw Failure.geometry
        }
        let count=state()
        guard count.count==6 else{throw Failure.scope}
        try step(966,{
            let origin=self.app.coordinate(withNormalizedOffset:.zero)
            origin.withOffset(CGVector(dx:area.midX-self.app.frame.minX,dy:area.midY-self.app.frame.minY)).tap()
        },{
            try self.ready(0)
            guard self.app.staticTexts["albums137-margin"].value as? String=="1" else{throw Failure.unexpected}
        })
        try press("art-edition-hide")
        try ready(0,"p",rails:false)
        guard let sheet=find("art-edition-sheet"),sheet.isHittable else {throw Failure.geometry}
        sheet.tap()
        try ready(0)
        guard app.staticTexts["albums137-margin"].value as? String=="1" else {throw Failure.unexpected}
    }
    private func variants()throws{
        try sheet()
        try press("art-edition-text")
        try save(0,"p")
        try press("art-edition-source")
        try save(0,"s")
        guard let page=find("art-edition-sheet") else{throw Failure.scope}
        page.doubleTap()
        try ready(0,"s",fit:false)
        try step(956,{try self.press("art-next")},{try self.ready(1,"s")})
        try save(1,"s")
        try step(955,{try self.press("art-previous")},{try self.ready(0,"s")})
        try press("art-edition-source")
        try ready(0,"p")
        try press("art-edition-text")
        try ready(0)
    }
    func run()throws{
        defer {app.terminate()}
        XCUIDevice.shared.orientation=pass==0 ? .landscapeLeft:.landscapeRight
        app.launchArguments=["-Albums137",String(book),String(pass),"-SpeechLocalMandarin","NO","-UITestDemo",
                             "-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
        app.launch()
        try until {self.app.frame.width>self.app.frame.height && self.app.buttons["albums137-enter"].exists}
        try press("albums137-enter")
        if book==6 {
            _=try button("panel-done")
            guard rows.isEmpty,app.staticTexts["albums137-state"].exists else{throw Failure.scope}
            for _ in 0..<3 {
                guard !app.buttons["art-collection"].exists,!app.buttons["art-done"].exists,
                      !app.buttons["art-index"].exists,!app.buttons["art-edition-export"].exists
                else {throw Failure.unexpected}
                RunLoop.current.run(until:Date().addingTimeInterval(0.12))
            }
            mark(913,9,1);try press("panel-done");mark(913,9,2)
            try until {self.app.staticTexts["albums137-parent"].exists}
            mark(913,18,3);mark(0,0,9)
            return
        }
        try press("art-collection")
        try until {self.app.buttons["art-done"].exists && !self.app.buttons["art-collection"].exists}
        for (n,e) in rows.enumerated() where e.2 {
            let target="art-entry-"+e.1
            _=try button(target)
            try step(e.0,{try self.press(target)},{try self.ready(n)})
            opens+=1
            if n==0 && book==1 {try variants()}
            try step(957,{try self.press("art-index")},{
                try self.until {
                    let active=self.app.buttons[target]
                    return active.exists && active.isSelected && active.isHittable &&
                        self.app.buttons["art-done"].exists && !self.app.buttons["art-index"].exists
                }
            })
        }
        guard opens>0,writes==(book==1 ? 3:0) else{throw Failure.unexpected}
        try step(913,{try self.press("art-done")},{
            _=try self.button("art-collection")
            guard !self.app.buttons["art-done"].exists,!self.app.buttons["art-index"].exists else{throw Failure.unexpected}
        })
        try press("panel-done")
        try until {self.app.staticTexts["albums137-parent"].exists}
        mark(0,0,9)
    }
}

extension FairiesUITests {
    @MainActor private func albumProbe137(_ book:Int)throws {
        continueAfterFailure=false
        let nonce=UInt64.random(in:100000000000000...999999999999999)
        for pass in 0...1 {try AlbumProbe137(book,pass,nonce).run()}
    }
    @MainActor func testAlbums137First()throws{try albumProbe137(1)}
    @MainActor func testAlbums137Second()throws{try albumProbe137(2)}
    @MainActor func testAlbums137Gale()throws{try albumProbe137(3)}
    @MainActor func testAlbums137Third()throws{try albumProbe137(4)}
    @MainActor func testAlbums137Single()throws{try albumProbe137(5)}
    @MainActor func testAlbums137Empty()throws{try albumProbe137(6)}
}

