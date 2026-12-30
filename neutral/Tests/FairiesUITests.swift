#if os(iOS) && targetEnvironment(simulator)
import Foundation
import UIKit
import XCTest
import CryptoKit
import ImageIO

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

/// Exercise the mounted, visible control. Never scroll the sheet itself to
/// find one of its toolbar buttons, or let a drag start in the Home area.
@MainActor private enum Interaction9 {
    static func title(_ app:XCUIApplication) {
        XCTAssertTrue(app.wait(for:.runningForeground,timeout:32),"foreground after launch")
        let current=app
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
        if ["蓝","绿","Neutral BG"].contains(id) {
            let buttons=app.buttons.matching(NSPredicate(format:"label == %@",id))
            let labels=app.staticTexts.matching(NSPredicate(format:"label == %@",id))
            if buttons.count==1, app.windows.containing(.button,identifier:id).count==1 {
                let button=buttons.firstMatch
                let rect=button.frame
                if button.isEnabled && button.isHittable && button.label==id &&
                    rect.width>=44 && rect.height>=44 && button.exists {
                    if count==1 && matches.firstMatch.elementType == .button && matches.firstMatch.frame==rect {
                        return button
                    }
                    if count==2 && labels.count==1 && app.buttons.matching(identifier:id).count==1 &&
                        app.staticTexts.matching(identifier:id).count==1 {
                        let child=labels.firstMatch
                        if !child.frame.isEmpty && child.frame.height<rect.height &&
                           rect.insetBy(dx:-1,dy:-1).contains(child.frame) &&
                           child.label==id && button.frame==rect { return button }
                    }
                }
            }
            XCTFail("invalid named tile "+details(app,id,line:line))
            return matches.firstMatch
        }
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

final class IndependentPortraitRoutes: XCTestCase {
    // Test runner sandbox only. Retain unmodified pixels from this app's own AX window.
    @MainActor private func windowProof14(_ code:Int,_ anchor:String) {
        var info=[0,0,0,0,0]
        func report(_ reason:Int,_ size:Int=0,_ digest:String="-",_ w:Int=0,_ h:Int=0) {
            let row="E14WIN \(code) \(reason) \(size) \(digest) \(w) \(h) \(info[0]) \(info[1]) \(info[2]) \(info[3]) \(info[4])\n"
            _ = fflush(nil)
            FileHandle.standardOutput.write(Data(row.utf8))
        }
        let keys=[1401:"portrait-order",1402:"portrait-order"]
        guard keys[code]==anchor,
              app.launchEnvironment["P14_ROOM"]==(code==1401 ? "natural":"360"),
              Bundle(for:IndependentPortraitRoutes.self).bundleIdentifier=="local.fairies.reader.uitests",
              app.launchArguments.contains("-R8Views"),app.launchArguments.contains("-ClassicDemo"),
              app.launchEnvironment["PORTRAIT_ROUTE"]=="guided",
              UUID(uuidString:app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"] ?? "") != nil
            else { report(1); return }
        // The game's own modal containers are exposed as alerts on iOS.
        // Reject every alert that does not actually own this precise game action.
        let companions=[1401:"portrait-clear",1402:"portrait-clear"]
        guard let peer=companions[code] else { report(1); return }
        let owners=app.windows.containing(.button,identifier:anchor)
        let buttons=app.buttons.matching(identifier:anchor)
        @MainActor func checkedWindow() -> (XCUIElement,CGRect)? {
            guard app.state == .runningForeground else { report(2);return nil }
            guard app.keyboards.count==0 else { report(15);return nil }
            guard owners.count==1,buttons.count==1 else { report(3);return nil }
            let window=owners.firstMatch,button=buttons.firstMatch
            let frame=window.frame, anchorFrame=button.frame
            guard frame.width.isFinite,frame.height.isFinite,
                  frame.width>=600,frame.width<=1100,frame.height>=300,frame.height<=530,
                  frame.width>frame.height*1.7,
                  app.frame.insetBy(dx:-1,dy:-1).contains(frame),
                  !anchorFrame.isEmpty,frame.intersects(anchorFrame) else { report(4);return nil }
            // A second identifier must be present in the very same application window.
            guard window.descendants(matching:.any).matching(identifier:peer).count==1
                else { report(16);return nil }
            let dialogs=app.alerts.count
            guard dialogs<=3,
                  dialogs==0 || app.alerts.containing(.any,identifier:anchor).count==dialogs
                else { report(17);return nil }
            guard app.state == .runningForeground else { report(2);return nil }
            return (window,frame)
        }
        guard let (window,frame)=checkedWindow() else { return }
        // EXIF codes describe the display transform of the native pixel grid.
        @MainActor func physical() -> Int {
            switch XCUIDevice.shared.orientation {
            case .landscapeLeft:return 8
            case .landscapeRight:return 6
            default:return 0
            }
        }
        let before=physical()
        let shot=window.screenshot()
        let bytes=shot.pngRepresentation
        guard let (_,after)=checkedWindow() else { return }
        guard after==frame, physical()==before else { report(5);return }
        guard bytes.count>1024,bytes.count<=8_000_000,
              bytes.prefix(8).elementsEqual([137,80,78,71,13,10,26,10])
            else { report(6); return }
        if let source=CGImageSourceCreateWithData(bytes as CFData,nil),
           let properties=CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
           let orientation=properties[kCGImagePropertyOrientation] as? NSNumber,
           (1...8).contains(orientation.intValue) { info[3]=orientation.intValue }
        let bitmap=shot.image
        if let cg=bitmap.cgImage {
            info[0]=cg.width
            info[1]=cg.height
        }
        switch bitmap.imageOrientation {
        case .up:info[2]=1
        case .down:info[2]=3
        case .left:info[2]=8
        case .right:info[2]=6
        case .upMirrored:info[2]=2
        case .downMirrored:info[2]=4
        case .leftMirrored:info[2]=5
        case .rightMirrored:info[2]=7
        @unknown default:info[2]=0
        }
        info[4]=before
        guard (0...3302).contains(info[0]),(0...3302).contains(info[1]) else { report(18);return }
        let digest=SHA256.hash(data:bytes).map { String(format:"%02x",$0) }.joined()
        let fm=FileManager.default
        guard let cache=fm.urls(for:.cachesDirectory,in:.userDomainMask).first
            else { report(7); return }
        let folder=cache.appendingPathComponent("EarlyViews14",isDirectory:true)
        do {
            try fm.createDirectory(at:folder,withIntermediateDirectories:true)
            try bytes.write(to:folder.appendingPathComponent("e14-\(code).png"),options:.atomic)
            report(0,bytes.count,digest,Int(frame.width.rounded()),Int(frame.height.rounded()))
        } catch { report(8) }
    }


    @MainActor private func item(_ id:String)->XCUIElement {
        app.descendants(matching:.any).matching(identifier:id).firstMatch
    }
    @MainActor private lazy var app=XCUIApplication()
    @MainActor private func open(_ route:String) throws {
        continueAfterFailure=true
        XCTAssertTrue(["base","guided","index"].contains(route))
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launchArguments=["-ClassicDemo","-R8Views","-SpeechLocalMandarin","NO","-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"]=UUID().uuidString
        app.launchEnvironment["PORTRAIT_ROUTE"]=route
        app.launch()
        Interaction9.title(app)

    }
    @MainActor private func ready(_ id:String)->XCUIElement {
        let e=item(id)
        XCTAssertTrue(e.waitForExistence(timeout:20),id)
        return e
    }
    private enum GuidedIssue: Error { case state, control }

    @MainActor private func observe(_ state: @autoclosure () throws -> Bool,_ event: Int = 0, line: UInt = #line) throws {
        let deadline=ProcessInfo.processInfo.systemUptime+4
        var accepted=try state()
        while !accepted && ProcessInfo.processInfo.systemUptime<deadline {
            Interaction9.pause()
            accepted=try state()
        }
        guard accepted else { XCTFail("guided state \(line)"); throw GuidedIssue.state }

    }
    @MainActor private func tap(_ key:String,_ event:Int,line:UInt = #line) throws {
        guard ["chapters","show-cast"].contains(key) else {throw GuidedIssue.control}
        let target=Interaction9.ready(app,key,line:line)
        let owners=app.windows.containing(.button,identifier:key)
        guard owners.count==1 else {throw GuidedIssue.control}
        let rect=target.frame, w=owners.firstMatch.frame
        guard target.exists,target.isEnabled,target.isHittable,target.identifier==key,
              w.width>w.height,rect.width>=44,rect.height>=44,w.contains(rect),
              target.frame==rect else {throw GuidedIssue.control}
        target.tap()
    }
    @MainActor private func posePoint(_ n:Int) {
        _ = fflush(nil)
        FileHandle.standardOutput.write(Data(("SHOT14 \(n)\n").utf8))
    }

    @MainActor private func waitForPicture(_ key:String) throws {
        // Read only the current frame's readiness. Never request permission or save.
        let deadline=ProcessInfo.processInfo.systemUptime+18
        repeat {
            let test=item(key)
            if test.exists && test.isEnabled { return }
            let visible=item(key=="portrait-export" ? "portrait-stage":"portrait-result")
            if visible.exists && visible.isHittable { return }
            Interaction9.pause()
        } while ProcessInfo.processInfo.systemUptime<deadline
        throw GuidedIssue.state
    }

    private struct Panel14 {
        let d:[Int]
        let bounds:CGRect
        let window:CGRect
        let buttons:[CGRect]
        let flags:Int
        let order:Int
        var visible:Bool {
            guard flags==127, order>0, !buttons[0].intersects(buttons[1]) else {return false}
            return buttons.allSatisfy {
                $0.width+0.000001>=44 && $0.height+0.000001>=44 &&
                $0.minX>=bounds.minX-0.001 && $0.maxX<=bounds.maxX+0.001 &&
                $0.minY>=bounds.minY-0.001 && $0.maxY<=bounds.maxY+0.001
            }
        }
        func emit(_ shape:Int,_ phase:Int,_ drags:Int) {
            var n=[shape,phase,drags,flags,order]+d
            for b in buttons {
                n += [b.minX-window.minX,b.minY-window.minY,b.width,b.height].map {Int(($0*1000).rounded())}
            }
            let line="P14CTRL "+n.map(String.init).joined(separator:" ")+"\n"
            FileHandle.standardOutput.write(Data(line.utf8))
        }
    }
    @MainActor private func sample14(_ shape:Int) -> Panel14? {
        guard app.state == .runningForeground,app.keyboards.count==0 else {return nil}
        let windows=app.windows.containing(.button,identifier:"portrait-order")
        let meter=item("portrait-local-frame")
        guard windows.count==1,meter.exists,let raw=meter.value as? String,raw.utf8.count<200 else {return nil}
        let d=raw.split(separator:",",omittingEmptySubsequences:false).compactMap{Int($0)}
        guard d.count==12,d.allSatisfy({(0...9000000).contains($0)}) else {return nil}
        let w=windows.firstMatch.frame, v=d.map{ CGFloat($0)/1000 }
        let width=v[0]-v[2]-v[4],height=v[1]-v[3]-v[5]
        guard w.width>w.height,abs(w.width-v[0])<0.01,abs(w.height-v[1])<0.01,
              width>=360,height>=360 else {return nil}
        if shape==1 {
            guard abs(width-v[6])<0.5,abs(height-v[7])<0.5 else {return nil}
        } else {
            guard d[6]==360000,d[7]==360000 else {return nil}
        }
        let room=CGRect(x:w.minX+v[2]+(width-v[6])/2,y:w.minY+v[3]+(height-v[7])/2,width:v[6],height:v[7])
        let panel=CGRect(x:w.minX+v[8],y:w.minY+v[9],width:v[10],height:v[11])
        guard panel.minX>=room.minX-0.34,panel.maxX<=room.maxX+0.34,
              panel.minY>=room.minY-0.34,panel.maxY<=room.maxY+0.34,
              panel.width>=88,panel.height>=44 else {return nil}
        var frames=[CGRect](),bits=0,order=0
        for (i,key) in ["portrait-clear","portrait-order"].enumerated() {
            let q=app.buttons.matching(identifier:key)
            let count=q.count
            if count==0 { frames.append(.zero); continue }
            guard count==1 else {return nil}
            let b=q.firstMatch
            let rect=b.frame
            guard [rect.minX,rect.minY,rect.width,rect.height].allSatisfy({$0.isFinite && abs($0)<9000}) else {return nil}
            frames.append(rect)
            bits |= 1<<(3*i)
            if b.isEnabled {bits |= 2<<(3*i)}
            if b.isHittable {bits |= 4<<(3*i)}
            if i==1 {
                let label=b.label
                if label=="中位在前" {order=1}
                if label=="中位在后" {order=2}
            }
        }
        let position=item("portrait-position-1")
        if position.exists,let value=position.value as? String {
            if value=="已放置" {bits |= 64}
            if value=="未放置" {bits |= 128}
        }
        return Panel14(d:d,bounds:panel,window:w,buttons:frames,flags:bits,order:order)
    }
    @MainActor private func current14(_ shape:Int) throws -> Panel14 {
        let deadline=ProcessInfo.processInfo.systemUptime+12
        repeat {
            if let x=sample14(shape) {return x}
            Interaction9.pause()
        } while ProcessInfo.processInfo.systemUptime<deadline
        throw GuidedIssue.state
    }
    @MainActor private func raise14(_ panel:Panel14) throws {
        let candidates=app.scrollViews.matching(identifier:"portrait-options")
        guard candidates.count==1 else {throw GuidedIssue.control}
        let strip=panel.bounds.intersection(candidates.firstMatch.frame)
        guard strip.width>=88,strip.height>=64,
              let motion=Motion9.scroll(in:strip,window:app.frame,down:false) else {throw GuidedIssue.control}
        let a=app.coordinate(withNormalizedOffset:CGVector(dx:motion.x,dy:motion.start))
        let b=app.coordinate(withNormalizedOffset:CGVector(dx:motion.x,dy:motion.end))
        guard strip.contains(a.screenPoint),strip.contains(b.screenPoint) else {throw GuidedIssue.control}
        a.press(forDuration:0.08,thenDragTo:b,withVelocity:.slow,thenHoldForDuration:0.16)
        Interaction9.pause()
    }
    @MainActor private func portrait14(_ shape:Int) throws {
        let base=(shape-1)*8
        app.launchEnvironment["P14_ROOM"]=shape==1 ? "natural":"360"
        try open("guided")
        var reached=false,attempted=false
        defer {
            if reached && !attempted {
                // Preserve a single guarded diagnostic frame. No successful step is implied.
                posePoint(16+shape)
                windowProof14(1400+shape,"portrait-order")
            }
            app.terminate()
        }
        posePoint(base)
        try tap("chapters",0)
        try observe(item("show-cast").waitForExistence(timeout:8))
        posePoint(base+1)
        try tap("show-cast",0)
        try observe(item("portrait-order").waitForExistence(timeout:12) && !item("setup-close").exists)
        posePoint(base+2)
        reached=true
        try waitForPicture("portrait-export")
        try observe((item("portrait-position-1").value as? String)=="已放置")
        var sample=try current14(shape)
        if shape==2 {
            let panels=app.descendants(matching:.any).matching(identifier:"portrait-options")
            let groups=panels.containing(.button,identifier:"portrait-order")
            guard groups.count==1,
                  groups.firstMatch.descendants(matching:.button).matching(identifier:"portrait-clear").count==1,
                  groups.firstMatch.descendants(matching:.button).matching(identifier:"portrait-order").count==1
            else { throw GuidedIssue.control }
            if !sample.visible {
                let until=ProcessInfo.processInfo.systemUptime+4
                repeat {
                    Interaction9.pause()
                    sample=try current14(shape)
                } while !sample.visible && ProcessInfo.processInfo.systemUptime<until
            }
        }
        sample.emit(shape,0,0)
        var drags=0
        while shape==1 && !sample.visible && drags<6 {
            try raise14(sample)
            drags+=1
            sample=try current14(shape)
        }
        let stable=try current14(shape)
        guard sample.visible,stable.visible,sample.buttons==stable.buttons,
              sample.order==stable.order,sample.d==stable.d else {throw GuidedIssue.control}
        stable.emit(shape,1,drags)
        posePoint(base+3)
        attempted=true
        windowProof14(1400+shape,"portrait-order")
        let atTap=try current14(shape)
        guard atTap.visible,atTap.order==stable.order,atTap.buttons==stable.buttons,
              atTap.d==stable.d else {throw GuidedIssue.control}
        posePoint(base+4)
        // A numeric observer around the original gesture. No AX reads are
        // added on success. Keep generic vs typed lookup distinguishable.
        let orderStart=ProcessInfo.processInfo.systemUptime
        var orderPolls=0, orderRead=0
        func orderCode(_ text:String) -> Int {
            text=="中位在前" ? 1 : (text=="中位在后" ? 2 : 3)
        }
        @MainActor func orderPoint(_ phase:Int,_ flags:Int=0,_ order:Int=0,_ drift:Int=0,
                                   _ typed:Int=0,_ delivered:Int=0) {
            let passed=ProcessInfo.processInfo.systemUptime-orderStart
            let ms=min(9999999,max(0,Int((passed*1000).rounded())))
            let values=[shape,phase,ms,min(999,orderPolls),orderRead,flags,order,drift,typed,delivered]
            let text="P17ORDER "+values.map(String.init).joined(separator:" ")+"\n"
            FileHandle.standardOutput.write(Data(text.utf8))
        }
        @MainActor func notedOrder(_ text:String)->String {
            orderPolls+=1
            orderRead=orderCode(text)
            if orderPolls==1 { orderPoint(2) }
            return text
        }
        let changed:Panel14
        orderPoint(0,atTap.flags,atTap.order)
        do {
            app.buttons.matching(identifier:"portrait-order").firstMatch.tap()
            orderPoint(1)
            try observe(notedOrder(item("portrait-order").label)==(stable.order==1 ? "中位在后":"中位在前"))
            orderPoint(3)
            changed=try current14(shape)
            var drift=0
            if !changed.visible {drift |= 1}
            if changed.order != 3-stable.order {drift |= 2}
            if changed.d != stable.d {drift |= 4}
            if changed.buttons != stable.buttons {drift |= 8}
            orderPoint(4,changed.flags,changed.order,drift)
            guard changed.visible,changed.order==3-stable.order,
                  changed.d==stable.d else {throw GuidedIssue.control}
        } catch {
            // The original failure is terminal even if either delayed probe
            // now sees the requested state.
            orderPoint(5)
            let meter=item("portrait-local-frame")
            var dispatched=999
            if meter.exists {
                let mark=meter.label
                if mark.hasPrefix("P17:"),let v=Int(mark.dropFirst(4)),
                   (v==0 || (v>=100 && v<=922 && [11,12,21,22].contains(v%100))) {
                    dispatched=v
                }
            }
            orderPoint(6,0,0,0,0,dispatched)
            let buttons=app.buttons.matching(identifier:"portrait-order")
            let count=buttons.count
            let typed=count==1 ? orderCode(buttons.firstMatch.label) : (count==0 ? 4:5)
            orderPoint(7,0,0,0,typed,dispatched)
            throw error
        }
        changed.emit(shape,2,drags)
        posePoint(base+5)
        app.buttons.matching(identifier:"portrait-clear").firstMatch.tap()
        try observe(!item("portrait-clear").isEnabled && !item("pose-list").exists &&
                    (item("portrait-position-1").value as? String)=="未放置")
        let cleared=try current14(shape)
        guard cleared.flags & 3 == 1, cleared.flags & 192 == 128,
              cleared.order==changed.order else {throw GuidedIssue.state}
        cleared.emit(shape,3,drags)
        posePoint(base+6)
        try observe(!item("portrait-clear").isEnabled)
        posePoint(base+7)
    }
    @MainActor func testNeutralWindows() throws {
        continueAfterFailure=true
        for shape in 1...2 {
            do { try portrait14(shape) }
            catch { XCTFail("P14 observation failed \(shape)") }
        }
    }
}
#if canImport(Darwin)
import Darwin
#endif
#endif
