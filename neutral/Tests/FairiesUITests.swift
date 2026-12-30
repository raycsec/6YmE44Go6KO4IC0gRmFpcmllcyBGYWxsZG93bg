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
    @MainActor private func windowProof13(_ code:Int,_ anchor:String) {
        var info=[0,0,0,0,0]
        func report(_ reason:Int,_ size:Int=0,_ digest:String="-",_ w:Int=0,_ h:Int=0) {
            let row="E13WIN \(code) \(reason) \(size) \(digest) \(w) \(h) \(info[0]) \(info[1]) \(info[2]) \(info[3]) \(info[4])\n"
            _ = fflush(nil)
            FileHandle.standardOutput.write(Data(row.utf8))
        }
        let keys=[1002:"portrait-setup",1008:"portrait-result-close",
                  1303:"setup-position-1",1311:"setup-background"]
        guard keys[code]==anchor,
              Bundle(for:IndependentPortraitRoutes.self).bundleIdentifier=="local.fairies.reader.uitests",
              app.launchArguments.contains("-R8Views"),app.launchArguments.contains("-ClassicDemo"),
              app.launchEnvironment["PORTRAIT_ROUTE"]=="guided",
              UUID(uuidString:app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"] ?? "") != nil
            else { report(1); return }
        // The game's own modal containers are exposed as alerts on iOS.
        // Reject every alert that does not actually own this precise game action.
        let companions=[1002:"portrait-order",1008:"portrait-result-hide",
                        1303:"standing_next_0",1311:"standing_back_1"]
        guard let peer=companions[code] else { report(1); return }
        let owners=app.windows.containing(.button,identifier:anchor)
        let buttons=app.buttons.matching(identifier:anchor)
        @MainActor func checkedWindow() -> (XCUIElement,CGRect)? {
            guard app.state == .runningForeground else { report(2);return nil }
            guard app.keyboards.count==0 else { report(15);return nil }
            guard owners.count==1,buttons.count==1 else { report(3);return nil }
            let window=owners.firstMatch,button=buttons.firstMatch
            let frame=window.frame
            guard frame.width.isFinite,frame.height.isFinite,
                  frame.width>=600,frame.width<=1100,frame.height>=300,frame.height<=530,
                  frame.width>frame.height*1.7,
                  app.frame.insetBy(dx:-1,dy:-1).contains(frame),
                  !button.frame.isEmpty,frame.intersects(button.frame) else { report(4);return nil }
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
        let folder=cache.appendingPathComponent("EarlyViews13",isDirectory:true)
        do {
            try fm.createDirectory(at:folder,withIntermediateDirectories:true)
            try bytes.write(to:folder.appendingPathComponent("e13-\(code).png"),options:.atomic)
            report(0,bytes.count,digest,Int(frame.width.rounded()),Int(frame.height.rounded()))
        } catch { report(8) }
    }


    @MainActor private func optionKey(_ key:String)->String {
        switch key {
        case "蓝": return "setup-option-pose-0"
        case "绿": return "setup-option-expression-0"
        case "Neutral BG": return "setup-option-background-0"
        default: return key
        }
    }
    // Only public test identifiers 1..4 and integer geometry leave this runner.
    @MainActor private func focusCode10(_ key:String) -> Int {
        switch key {
        case "portrait-result":return 1
        case "standing_back_1":return 2
        case "standing_back_2":return 3
        case "setup-background":return 4
        default:return 0
        }
    }
    // On this 3x phone, both edges must still coincide with physical pixels.
    // Never round a smaller tap area up to 44 pt or change any other route.
    @MainActor private func tallEnough11(_ key:String,_ rect:CGRect) -> Bool {
        if rect.height>=44 { return true }
        let lo=rect.minY, hi=rect.maxY
        guard key=="standing_back_1", lo.isFinite, hi.isFinite,
              lo>=0, hi<=1100, rect.size.height>0,
              44-rect.height<=2*max(lo.ulp,hi.ulp) else { return false }
        let a=lo*3, b=hi*3
        return abs(a-a.rounded())<=2*a.ulp && abs(b-b.rounded())<=2*b.ulp &&
               b.rounded()-a.rounded()==132
    }
    @MainActor private func sample10(_ key:String,_ phase:Int,_ stable:CGRect?=nil) -> CGRect? {
        let code=focusCode10(key)
        guard code>0 else { return nil }
        let any=app.descendants(matching:.any).matching(identifier:key)
        let buttons=app.buttons.matching(identifier:key)
        let owners=app.windows.containing(.button,identifier:key)
        let counts=[any.count,buttons.count,owners.count]
        var rect=CGRect.zero, window=CGRect.zero, mask=0
        if counts==[1,1,1] {
            let target=any.firstMatch
            if target.exists {
                rect=target.frame
                window=owners.firstMatch.frame
                if target.identifier==key { mask |= 1 }
                if target.isEnabled { mask |= 2 }
                if target.isHittable { mask |= 4 }
                if rect.width>=44 && tallEnough11(key,rect) { mask |= 8 }
                if window.width.isFinite && window.width>=window.height &&
                   window.height>0 && window.contains(rect) { mask |= 16 }
                if buttons.firstMatch.frame==rect && rect==target.frame { mask |= 32 }
                if stable==rect { mask |= 64 }
            }
        }
        let good=mask==127
        if phase==0 || phase==2 || good {
            let coords=[rect.minX,rect.minY,rect.width,rect.height,window.width,window.height].map {
                $0.isFinite && abs($0)<50000 ? Int(($0*1000).rounded()) : -50000000
            }
            let nums=[code,phase,mask]+counts+coords
            let line="FX10 "+nums.map { String($0) }.joined(separator:" ")+"\n"
            _ = fflush(nil)
            FileHandle.standardOutput.write(Data(line.utf8))
        }
        return mask & 63 == 63 ? rect:nil
    }
    @MainActor private func stable10(_ key:String) {
        guard (1...3).contains(focusCode10(key)) else { return }
        let deadline=ProcessInfo.processInfo.systemUptime+5
        var prior:CGRect?
        repeat {
            let rect=sample10(key,1,prior)
            if let rect,rect==prior { return }
            prior=rect
            Interaction9.pause()
        } while ProcessInfo.processInfo.systemUptime<deadline
        _ = sample10(key,2)
        XCTFail("Unstable or obscured portrait button \(focusCode10(key))")
    }

    @MainActor private func item(_ id:String)->XCUIElement {
        app.descendants(matching:.any).matching(identifier:optionKey(id)).firstMatch
    }
    @MainActor private lazy var app=XCUIApplication()
    @MainActor private func open(_ route:String) throws {
        continueAfterFailure=false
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
    private func pv12(_ code:Int) {
        FileHandle.standardOutput.write(Data(("PV12 gate \(code)\n").utf8))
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
    @MainActor private func tap(_ key: String,_ event: Int,line: UInt = #line) throws {
        pv12(1)
        _ = sample10(key,0)
        let box=key=="portrait-setup" ? "@first" : ""
        let target=Interaction9.ready(app,optionKey(key),box:box,line:line)
        pv12(2)
        if key=="setup-background" { _ = sample10(key,2) }
        stable10(key)
        pv12(3)
        let owners=app.windows.containing(.button,identifier:optionKey(key))
        guard owners.count==1 else {
            XCTFail("guided owner \(line)"); throw GuidedIssue.control
        }
        let bounds=target.frame
        let window=owners.firstMatch.frame
        let named=["蓝","绿","Neutral BG"].contains(key)
        guard target.exists, target.isHittable, target.isEnabled,
              target.identifier==optionKey(key),
              named ? target.label==key : target.identifier==key,
              window.width>=window.height, window.height>0, window.width.isFinite,
              bounds.width>=44, tallEnough11(key,bounds), window.contains(bounds),
              bounds==target.frame else {
            XCTFail("guided target \(line)"); throw GuidedIssue.control
        }
        if key.hasPrefix("setup-position-") {
            let fields=[bounds.minX,bounds.minY,bounds.width,bounds.height,window.width,window.height]
            let numbers=fields.map { Int(($0*1000).rounded()) }
            let line="PV12 rect "+numbers.map(String.init).joined(separator:" ")+"\n"
            FileHandle.standardOutput.write(Data(line.utf8))
        }
        pv12(4)

        target.tap()

        pv12(5)
    }
    @MainActor private func mainPlacement() throws -> [String] {
        try observe(item("portrait-setup").waitForExistence(timeout:8) && !item("setup-close").exists)
        let ids=["portrait-position-0","portrait-position-1","portrait-position-2","actor-list","pose-list"]
        let names=ids.map { item($0).label }
        try observe(!names.contains("") && !names[0].contains("◆") && names[1].contains("◆") &&
                    !names[2].contains("◆") && names[3].contains("海港"))
        return names
    }
    @MainActor private func placementLabels() -> [String] {
        (0..<3).map { item("setup-position-\($0)").label }
    }
    @MainActor private func emptyPlacement() throws -> [String] {
        try observe(item("standing_next_0").waitForExistence(timeout:8))
        let labels=placementLabels()
        try observe(Set(labels).count==3 && !labels.contains("") && !labels.contains { $0.contains("海港") })
        try observe(placement(labels,0))
        return labels
    }
    @MainActor private func placement(_ original: [String],_ mask: Int,
                                      faces: Bool = false, complete: Bool = false) -> Bool {
        let next=faces ? "standing_next_1":"standing_next_0"
        guard item(next).waitForExistence(timeout:8),
              item(next).isEnabled == (!faces || complete),
              item("standing_back_0").exists == faces, !item("standing_clear").exists else { return false }
        let names=placementLabels()
        for i in 0..<3 {
            let filled = mask & (1 << i) != 0
            guard item("setup-position-\(i)").isEnabled == (!faces || filled) else { return false }
            if filled {
                guard names[i] != original[i] && names[i].contains("海港") else { return false }
                if faces && names[i].contains("绿") != complete { return false }
            } else if names[i] != original[i] { return false }
        }
        return true
    }
    @MainActor private func panel(_ marker: String,_ hidden: String) -> Bool {
        item(marker).waitForExistence(timeout:8) && item(marker).isEnabled && !item(hidden).exists
    }
    @MainActor private func previewCodes(_ keys:[String]) -> String {
        var states=[app.state == .runningForeground ? 1 : 0,app.alerts.count,app.keyboards.count]
        for key in keys {
            let nodes=app.descendants(matching:.any).matching(identifier:optionKey(key))
            let count=nodes.count
            if count==0 { states.append(0);continue }
            if count>1 { states.append(4);continue }
            let control=nodes.firstMatch
            states.append(!control.isEnabled ? 1 : control.isHittable ? 3:2)
        }
        return states.map(String.init).joined(separator:",")
    }
    @MainActor private func poseOptions() -> Bool {
        let limit=ProcessInfo.processInfo.systemUptime+14
        repeat {
            if item("standing_clear").exists && item("standing_clear").isEnabled &&
                !item("standing_next_0").exists && !item("setup-position-1").exists &&
                item("蓝").exists {
                return true
            }
            Interaction9.pause()
        } while ProcessInfo.processInfo.systemUptime<limit
        let flags=previewCodes(["standing_clear","standing_next_0","setup-position-1",
                                "蓝","setup-group-0","standing_type_normal","setup-close"])
        let buttons=app.buttons.matching(NSPredicate(format:"label == %@", "蓝")).count
        FileHandle.standardOutput.write(Data(("PV12 chooser \(flags) \(buttons)\n").utf8))
        XCTFail("chooser flags \(flags) labels \(buttons)")
        return false
    }
    @MainActor private func backdrop(_ selected: Bool) -> Bool {
        panel("setup-background","setup-confirm") && item("standing_back_1").isEnabled &&
        item("standing_next_2").exists && item("standing_next_2").isEnabled==selected
    }


    @MainActor private func posePoint(_ n:Int) {
        _ = fflush(nil)
        FileHandle.standardOutput.write(Data(("SHOT13 \(n)\n").utf8))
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

    @MainActor func testNeutralWindows() throws {
        try open("guided")
        defer { app.terminate() }
        posePoint(0)
        try tap("chapters",0)
        try observe(item("show-cast").waitForExistence(timeout:8))
        posePoint(1)
        try tap("show-cast",0)
        _ = try mainPlacement()
        try observe(!item("standing_next_0").exists)
        try waitForPicture("portrait-export")
        posePoint(2)
        windowProof13(1002,"portrait-setup")

        try tap("portrait-setup",0)
        let original=try emptyPlacement()
        try observe(!item("portrait-setup").exists)
        posePoint(3)
        windowProof13(1303,"setup-position-1")

        try tap("setup-position-1",0)
        try observe(poseOptions())
        posePoint(4)
        try tap("蓝",0)
        try observe(placement(original,2))
        posePoint(5)
        try tap("standing_next_0",0)
        try observe(placement(original,2,faces:true))
        posePoint(6)
        try tap("setup-position-1",0)
        try observe(panel("绿","standing_next_1") && !item("standing_clear").exists)
        posePoint(7)
        try tap("绿",0)
        try observe(placement(original,2,faces:true,complete:true))
        posePoint(8)
        try tap("standing_next_1",0)
        try observe(backdrop(false) && !item("standing_next_1").exists)
        posePoint(9)
        windowProof13(1311,"setup-background")

        let previous=item("setup-background").label
        try tap("setup-background",0)
        try observe(panel("Neutral BG","setup-background"))
        posePoint(10)
        try tap("Neutral BG",0)
        try observe(backdrop(true))
        let chosen=item("setup-background").label
        try observe(!chosen.isEmpty && previous != chosen)
        posePoint(11)
        try tap("standing_next_2",0)
        try observe(panel("standing_back_2","setup-background") && item("setup-confirm").isEnabled)
        posePoint(12)
        try tap("setup-confirm",0)
        _ = ready("portrait-result-close")
        try waitForPicture("portrait-result-export")
        posePoint(13)
        windowProof13(1008,"portrait-result-close")
        posePoint(14)
    }
}
#if canImport(Darwin)
import Darwin
#endif
#endif
