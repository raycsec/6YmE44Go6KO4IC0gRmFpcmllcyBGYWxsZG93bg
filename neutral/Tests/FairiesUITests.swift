#if os(iOS) && targetEnvironment(simulator)
import Foundation
import UIKit
import XCTest

final class EV14Tests: XCTestCase {
    @MainActor func testAX01Baseline921() { AXTrial25(1).run() }
    @MainActor func testAX02GenericStart922() { AXTrial25(2).run() }
    @MainActor func testAX03GenericChapters923() { AXTrial25(3).run() }
    @MainActor func testAX04ClassicStart924() { AXTrial25(4).run() }
    @MainActor func testAX05ClassicChapters925() { AXTrial25(5).run() }
    @MainActor func testAX06Reading926() { AXTrial25(6).run() }
}

@MainActor private final class AXTrial25 {
    private struct Row {
        var state = 0, windows = 0, alerts = 0
        var any = 0, buttons = 0, others = 0, labels = 0, owners = 0
        var type = 0, kind = 0, flags = 0
        var frame = CGRect.zero, window = CGRect.zero, root = CGRect.zero
        var nestedButtons = 0, nestedLabels = 0, nested = 0
        var visible: Bool { flags & (1 | 16 | 32 | 256) == (1 | 16 | 32 | 256) }
        var safe: Bool { visible && flags & 128 != 0 && buttons == 1 && kind == 1 && owners == 1 }
    }
    private let app = XCUIApplication()
    private let method: Int
    private let mode: String
    private let keys: [String]
    private let began = ProcessInfo.processInfo.systemUptime
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private var sequence = 0

    init(_ method: Int) {
        self.method = method
        switch method {
        case 2: mode = "-UITestDemoHome"; keys = ["start", "next-line", "reader-menu"]
        case 3: mode = "-UITestDemoHome"; keys = ["chapters", "chapter-search", "chapter-list"]
        case 4: mode = "-ClassicDemo"; keys = ["start", "next-line", "reader-menu"]
        case 5: mode = "-ClassicDemo"; keys = ["chapters", "album", "chapters-index"]
        default: mode = "-UITestDemo"; keys = ["reader-menu", "generic-menu-list", "panel-done"]
        }
    }

    private func valid(_ frame: CGRect) -> Bool {
        !frame.isNull && !frame.isEmpty && [frame.minX, frame.minY, frame.width, frame.height].allSatisfy {
            $0.isFinite && abs($0) < 50_000
        }
    }

    private func rect(_ value: CGRect) -> [Int] {
        guard valid(value) else { return [0,0,0,0] }
        return [value.minX,value.minY,value.width,value.height].map { Int(($0 * 100).rounded()) }
    }

    private func emit(_ phase: Int, _ key: Int, _ row: Row, rank: Int = 0) {
        sequence += 1
        let ms = min(3600000, max(0, Int((now - began) * 1000)))
        var f = [method, sequence, ms, phase, key, rank, row.state, row.windows, row.alerts]
        f += [row.any, row.buttons, row.others, row.labels, row.owners]
        f += [row.type, row.kind, row.flags]
        f += rect(row.frame)
        f += rect(row.window)
        f += [row.nestedButtons,row.nestedLabels,row.nested]
        let values = f.map { String($0) }.joined(separator:" ")
        FileHandle.standardOutput.write(Data(("FF25 " + values + "\n").utf8))
    }

    private func count(_ q: XCUIElementQuery) -> Int { min(9999, q.count) }

    private func family(_ item: XCUIElement) -> Int {
        switch item.elementType {
        case .button: return 1
        case .other: return 2
        case .staticText: return 3
        case .image: return 4
        case .textField: return 5
        case .searchField: return 6
        case .scrollView: return 7
        case .table: return 8
        case .collectionView: return 9
        case .group: return 10
        default: return 11
        }
    }

    private func matches(_ kind: Int, _ key: String) -> Bool {
        switch key {
        case "chapter-search": return kind == 5 || kind == 6
        case "chapter-list", "generic-menu-list": return (7...10).contains(kind) || kind == 2
        default: return kind == 1
        }
    }

    private func row(_ base: Row, item: XCUIElement, key: String, relations: Bool) -> Row {
        var r = base
        guard item.exists else { return r }
        r.flags |= 1
        r.type = Int(item.elementType.rawValue)
        r.kind = family(item)
        if item.isEnabled { r.flags |= 2 }
        if item.isHittable { r.flags |= 4 }
        if item.isSelected { r.flags |= 8 }
        if matches(r.kind,key) { r.flags |= 32 }
        let f = item.frame
        if valid(f) {
            r.frame = f
            let center = CGPoint(x:f.midX, y:f.midY)
            if valid(r.root), r.root.width > r.root.height, r.root.contains(center),
               valid(r.window), r.window.contains(center) { r.flags |= 16 }
            if min(f.width, f.height) >= 43.99 { r.flags |= 64 }
        }
        if relations && r.any > 1 {
            // Inspect only matching identifiers, without accessing label or value text.
            r.nested = count(item.descendants(matching:.any).matching(identifier:key))
            if r.nested > 0 {
                r.nestedButtons = count(item.buttons.matching(identifier:key))
                r.nestedLabels = count(item.staticTexts.matching(identifier:key))
            }
        }
        return r
    }

    private func scan(_ index: Int, enumerate: Bool, previous: Row? = nil) -> (Row,[Row]) {
        let key = keys[index]
        var base = Row()
        let state = app.state
        base.state = Int(state.rawValue)
        guard state == .runningForeground else { return (base,[]) }
        base.alerts = count(app.alerts)
        if base.alerts == 0 { base.flags |= 256 }
        base.root = app.frame
        let windows = app.windows
        base.windows = count(windows)
        let buttons = app.buttons.matching(identifier:key)
        let others = app.otherElements.matching(identifier:key)
        let all = app.descendants(matching:.any).matching(identifier:key)
        base.buttons = count(buttons)
        base.others = count(others)
        base.any = count(all)
        base.labels = count(app.staticTexts.matching(identifier:key))
        let owners = windows.containing(base.buttons > 0 ? .button : .any, identifier:key)
        base.owners = count(owners)
        if base.owners == 1 {
            base.window = owners.firstMatch.frame
        } else if base.windows == 1 {
            base.window = windows.firstMatch.frame
        }
        var selected = base
        var details: [Row] = []
        if base.buttons == 1 {
            selected = row(base, item:buttons.firstMatch, key:key, relations:false)
        }
        if enumerate || index != 0 {
            // Count the full set, bound the trace if a broad container propagates its ID.
            for i in 0..<min(base.any, 12) {
                let r: Row
                if base.any == 1 && base.buttons == 1 && selected.kind == 1 {
                    r = selected
                } else {
                    r = row(base, item:all.element(boundBy:i), key:key, relations:enumerate)
                }
                if enumerate { details.append(r) }
                if index != 0 && r.visible && (!selected.visible || selected.kind == 2) { selected = r }
                if !enumerate && selected.visible { break }
            }
        }
        if let old = previous, old.buttons == 1, old.visible, old.owners == 1,
           old.frame == selected.frame, old.window == selected.window, old.root == selected.root {
            selected.flags |= 128
        }
        return (selected,details)
    }

    private func inspectTitle() -> Row {
        var before: Row?
        let end = now + 14
        for attempt in 0..<4 {
            let (r,_) = scan(0, enumerate:false, previous:before)
            emit(2,0,r)
            before = r
            if r.safe || now >= end { break }
            if attempt < 3 { RunLoop.current.run(until:Date().addingTimeInterval(0.25)) }
        }
        let (last,details) = scan(0, enumerate:true, previous:before)
        emit(2,0,last)
        for (i,r) in details.enumerated() { emit(3,0,r,rank:i+1) }
        return last
    }

    private func afterTap(_ source: Row) {
        var final = source
        for attempt in 0..<3 {
            RunLoop.current.run(until:Date().addingTimeInterval(attempt == 0 ? 0.35 : 0.5))
            let first = scan(1, enumerate:true)
            let second = scan(2, enumerate:true)
            emit(6,1,first.0)
            emit(6,2,second.0)
            if attempt < 2 && !(first.0.visible && second.0.visible) { continue }
            for (i,r) in first.1.enumerated() { emit(7,1,r,rank:i+1) }
            for (i,r) in second.1.enumerated() { emit(7,2,r,rank:i+1) }
            if first.0.visible { final.flags |= 512 }
            if second.0.visible { final.flags |= 1024 }
            break
        }
        final.state = Int(app.state.rawValue)
        if app.state == .runningForeground {
            final.alerts = count(app.alerts)
            if count(app.buttons.matching(identifier:keys[0])) > 0 { final.flags |= 2048 }
        }
        emit(8,0,final)
    }

    func run() {
        let device = XCUIDevice.shared
        let old = device.orientation
        defer {
            app.terminate()
            if old.isLandscape || old.isPortrait { device.orientation = old }
        }
        device.orientation = .landscapeLeft
        app.launchArguments = [mode,"-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN",
                               "-SpeechLocalMandarin","NO"]
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"] = UUID().uuidString
        if method == 1 { app.launchEnvironment["FF25_BASELINE"] = "1" }
        var launch = Row()
        emit(0,0,launch)
        app.launch()
        let active = app.wait(for:.runningForeground,timeout:15)
        launch.state = Int(app.state.rawValue)
        emit(1,0,launch)
        guard active else { emit(9,0,launch); return }
        let source = inspectTitle()
        let selected = app.buttons.matching(identifier:keys[0])
        guard source.safe,source.flags & 2 != 0,app.state == .runningForeground,
              app.alerts.count == 0, app.frame == source.root, selected.count == 1,
              selected.firstMatch.exists, selected.firstMatch.isEnabled, selected.firstMatch.frame == source.frame,
              app.windows.containing(.button,identifier:keys[0]).firstMatch.frame == source.window else {
            emit(9,0,source)
            return
        }
        let origin = app.coordinate(withNormalizedOffset:CGVector(dx:0,dy:0))
        let center = origin.withOffset(CGVector(dx:source.frame.midX-source.root.minX,
                                                dy:source.frame.midY-source.root.minY))
        emit(4,0,source)
        center.tap()
        emit(5,0,source)
        afterTap(source)
    }
}
#endif
