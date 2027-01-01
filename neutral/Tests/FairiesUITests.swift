#if os(iOS) && targetEnvironment(simulator)
import Foundation
import UIKit
import XCTest

// A terminal XCTest here means observations were recorded, not a feature pass.
final class EV14Tests: XCTestCase {
    @MainActor func testHitGeneric911() { FF24Visit(1).run() }
    @MainActor func testHitClassic912() { FF24Visit(2).run() }
    @MainActor func testHitReader913() { FF24Visit(3).run() }
    @MainActor func testHitUIKit914() { FF24Visit(4).run() }
    @MainActor func testHitSwiftUI915() { FF24Visit(5).run() }
}

@MainActor private final class FF24Visit {
    private struct Sample {
        var count = 0, flags = 0, windows = 0, alerts = 0
        var frame = CGRect.zero, root = CGRect.zero, owner = CGRect.zero
        var telemetry = [0, 0, 0, 0]
        var safe: Bool { flags & (1 | 8 | 32 | 64) == (1 | 8 | 32 | 64) && alerts == 0 }
    }
    private let app = XCUIApplication()
    private let method: Int
    private var seq = 0
    private let began = ProcessInfo.processInfo.systemUptime
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private var prior = [0, 0, 0, 0]

    init(_ number: Int) { method = number }

    private func emit(_ phase: Int, _ s: Sample) {
        seq += 1
        let ms = max(0, min(3600000, Int((now - began) * 1000)))
        let r = s.frame
        let rect = [r.minX, r.minY, r.width, r.height].map {
            $0.isFinite && $0 > 0 && $0 < 50000 ? Int($0.rounded()) : 0
        }
        var fields = [method, seq, ms, phase, s.count, s.flags]
        fields += rect
        fields += [s.windows, s.alerts]
        fields += s.telemetry
        let line = fields.map { String($0) }.joined(separator: " ")
        FileHandle.standardOutput.write(Data(("FF24 " + line + "\n").utf8))
    }

    private func valid(_ r: CGRect) -> Bool {
        !r.isNull && !r.isEmpty && [r.minX, r.minY, r.width, r.height].allSatisfy {
            $0.isFinite && abs($0) < 50000
        }
    }

    private func query(_ key: String) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(identifier: key)
    }

    private func visible(_ key: String) -> Bool {
        let q = query(key)
        guard q.count == 1 else { return false }
        let node = q.firstMatch
        return node.exists && valid(node.frame) && app.frame.intersects(node.frame)
    }

    // Only the diagnostic element on the neutral window is read, strictly as
    // four bounded decimal numbers. The last known value is retained without
    // bit 2048 if a presented sheet obscures the observer.
    private func telemetry(_ s: inout Sample) {
        s.telemetry = prior
        let q = query("ff24-status")
        guard q.count == 1, q.firstMatch.exists else { return }
        let words = q.firstMatch.label.split(separator: " ")
        let fields = words.compactMap { Int($0) }
        guard words.count == 4, fields.count == 4,
              fields.allSatisfy({ (0...999).contains($0) }),
              fields[0] <= 255, fields[1] <= 255, fields[3] <= 511 else { return }
        s.telemetry = fields
        prior = fields
        s.flags |= 2048
    }

    private func observe(_ key: String, _ before: Sample?, tapped: Bool) -> Sample {
        var s = Sample()
        if tapped { s.flags |= 1024 }
        guard app.state == .runningForeground else { return s }
        s.flags |= 64
        s.alerts = min(999, app.alerts.count)
        s.windows = min(999, app.windows.count)
        s.root = app.frame
        let q = query(key)
        s.count = min(999, q.count)
        if s.count == 0 { s.flags |= 512 }
        if s.count == 1, q.firstMatch.exists {
            let node = q.firstMatch
            s.flags |= 1
            if node.isEnabled { s.flags |= 2 }
            if node.isHittable { s.flags |= 4 }
            let r = node.frame
            if valid(r) {
                s.frame = r
                if min(r.width, r.height) >= 43.99 { s.flags |= 16 }
                let owners = app.windows.containing(.any, identifier: key)
                if owners.count == 1, owners.firstMatch.exists {
                    s.owner = owners.firstMatch.frame
                    let center = CGPoint(x: r.midX, y: r.midY)
                    if valid(s.root), valid(s.owner), s.root.width > s.root.height,
                       s.owner.contains(center), s.root.contains(center) {
                        s.flags |= 8
                    }
                }
                if let b = before, b.flags & 8 != 0, b.frame == r,
                   b.owner == s.owner, b.root == s.root, b.alerts == 0 {
                    s.flags |= 32
                }
            }
        }
        telemetry(&s)
        if tapped {
            if method <= 3 {
                let a = method == 3 ? "generic-menu-list" : "next-line"
                let b = method == 3 ? "panel-done" : "reader-menu"
                if visible(a) { s.flags |= 128 }
                if visible(b) { s.flags |= 256 }
            } else {
                if visible(key + "1") { s.flags |= 128 }
                let expected = ["ff24-u": 4, "ff24-s": 8, "ff24-m": 16, "ff24-z": 256][key] ?? 0
                if s.flags & 2048 != 0 && s.telemetry[3] & expected != 0 { s.flags |= 256 }
            }
            if s.flags & (128 | 256 | 512) == (128 | 256 | 512), s.alerts == 0 {
                s.flags |= 4096
            }
        }
        return s
    }

    private func probe(_ key: String, offset: Int) -> Sample {
        var s = Sample()
        var previous: Sample?
        let deadline = now + 8
        for index in 0..<5 {
            s = observe(key, previous, tapped: false)
            emit(2 + offset, s)
            if s.safe || index == 4 || now >= deadline { break }
            previous = s
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        guard s.safe, app.state == .runningForeground, app.frame == s.root,
              app.alerts.count == 0, query(key).count == 1,
              query(key).firstMatch.frame == s.frame else {
            emit(8, s)
            return s
        }
        // The sole diagnostic gesture is anchored to the app, never the
        // target's AX hit point. Failed isHittable does not veto this gesture.
        let origin = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
        let center = origin.withOffset(CGVector(dx: s.frame.midX - s.root.minX,
                                                dy: s.frame.midY - s.root.minY))
        emit(3 + offset, s)
        center.tap()
        s.flags |= 1024
        emit(4 + offset, s)
        let end = now + 8
        for index in 0..<5 {
            RunLoop.current.run(until: Date().addingTimeInterval(index == 0 ? 0.30 : 0.45))
            s = observe(key, nil, tapped: true)
            emit(5 + offset, s)
            if s.flags & 4096 != 0 || index == 4 || now >= end { break }
        }
        emit(6 + offset, s)
        return s
    }

    func run() {
        let device = XCUIDevice.shared
        let old = device.orientation
        defer {
            app.terminate()
            if old.isLandscape || old.isPortrait { device.orientation = old }
        }
        device.orientation = .landscapeLeft
        let mode = method == 2 ? "-ClassicDemo" : (method == 3 ? "-UITestDemo" : "-UITestDemoHome")
        app.launchArguments = [mode, "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
                               "-SpeechLocalMandarin", "NO"]
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"] = UUID().uuidString
        app.launchEnvironment["FF24_SCOPE"] = String(method)
        var last = Sample()
        emit(0, last)
        app.launch()
        let active = app.wait(for: .runningForeground, timeout: 15)
        if active { last.flags |= 64 }
        emit(1, last)
        guard active else { emit(8, last); emit(7, last); return }
        let targets: [String]
        switch method {
        case 1, 2: targets = ["start"]
        case 3: targets = ["reader-menu"]
        case 4: targets = ["ff24-u"]
        default: targets = ["ff24-s", "ff24-m", "ff24-z"]
        }
        for (index, key) in targets.enumerated() {
            last = probe(key, offset: 10 * index)
        }
        emit(7, last)
    }
}
#endif
