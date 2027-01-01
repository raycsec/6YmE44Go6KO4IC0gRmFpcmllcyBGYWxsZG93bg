#if os(iOS) && targetEnvironment(simulator)
import Foundation
import UIKit
import XCTest

// Disposable neutral simulator only. Each XCTest run receives a new profile.
final class EV14Tests: XCTestCase {
    @MainActor func testFocusGeneric901() { exercise(1) }
    @MainActor func testFocusGeneric902() { exercise(2) }
    @MainActor func testFocusClassic903() { exercise(3) }
    @MainActor func testFocusClassic904() { exercise(4) }

    @MainActor private func exercise(_ method: Int) {
        continueAfterFailure = false
        let code = TitleFocus23(method).run()
        if code != 1 { XCTFail(String(code)) }
    }
}

@MainActor private final class TitleFocus23 {
    private struct Observation {
        var appState = -1, alerts = -1
        var all = -1, buttons = -1, windows = -1, owners = -1, buttonOwners = -1, role = -1
        var flags = 0
        var frame = CGRect.zero, window = CGRect.zero
        var primary = -1, secondary = -1
    }

    private let method: Int
    private let identifier: String
    private let destination: (String, String)
    private let app = XCUIApplication()
    private var sequence = 0
    private let began = ProcessInfo.processInfo.systemUptime
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    init(_ number: Int) {
        method = number
        identifier = number.isMultiple(of: 2) ? "chapters" : "start"
        switch number {
        case 2: destination = ("chapter-search", "chapter-list")
        case 4: destination = ("album", "chapters-index")
        default: destination = ("next-line", "reader-menu")
        }
    }

    private func coords(_ rect: CGRect) -> [Int] {
        [rect.minX, rect.minY, rect.width, rect.height].map {
            guard $0.isFinite, abs($0) < 50_000 else { return 0 }
            return Int(($0 * 100).rounded())
        }
    }

    // FF23 + exactly 24 integers. No labels, snapshots, values, paths, or profile IDs.
    private func emit(_ phase: Int, _ x: Observation, result: Int = 0) {
        sequence += 1
        let elapsed = min(3_600_000, max(0, Int((now - began) * 1000)))
        var values = [method, sequence, elapsed, phase, x.appState, x.alerts]
        values += [x.all, x.buttons, x.windows, x.owners, x.buttonOwners, x.role, x.flags]
        values += coords(x.frame)
        values += coords(x.window)
        values += [x.primary, x.secondary, result]
        let record = values.map { String($0) }.joined(separator: " ")
        FileHandle.standardOutput.write(Data(("FF23 " + record + "\n").utf8))
    }

    private func valid(_ r: CGRect) -> Bool {
        !r.isNull && !r.isEmpty &&
            [r.minX, r.minY, r.width, r.height].allSatisfy { $0.isFinite && abs($0) < 50_000 }
    }

    private func count(_ q: XCUIElementQuery) -> Int { min(9999, q.count) }

    private func destinationState(_ key: String, container: Bool = false) -> (Int, Bool) {
        let q = app.descendants(matching: .any).matching(identifier: key)
        let n = count(q)
        guard n == 1 else { return (n, false) }
        let element = q.firstMatch
        guard element.exists, valid(element.frame) else { return (n, false) }
        // chapter-list is the scroll container of the actionable search field.
        return (n, container || (element.isEnabled && element.isHittable))
    }

    private func observe(after: Bool) -> Observation {
        var result = Observation()
        let state = app.state
        result.appState = Int(state.rawValue)
        guard state == .runningForeground else { return result }
        result.alerts = count(app.alerts)
        let all = app.descendants(matching: .any).matching(identifier: identifier)
        let buttons = app.buttons.matching(identifier: identifier)
        let owners = app.windows.containing(.any, identifier: identifier)
        let buttonOwners = app.windows.containing(.button, identifier: identifier)
        result.all = count(all)
        result.buttons = count(buttons)
        result.windows = count(app.windows)
        result.owners = count(owners)
        result.buttonOwners = count(buttonOwners)
        if result.all == 0 && result.buttons == 0 { result.flags |= 1024 }
        let host = result.buttonOwners == 1 ? buttonOwners : owners
        if (result.buttonOwners == 1 || result.owners == 1), host.firstMatch.exists {
            let rect = host.firstMatch.frame
            if valid(rect) {
                result.window = rect
                if rect.width > rect.height { result.flags |= 16 }
            }
        }
        if result.buttons == 1 || result.all == 1 {
            let element = result.buttons == 1 ? buttons.firstMatch : all.firstMatch
            if element.exists {
                result.flags |= 1
                result.role = Int(element.elementType.rawValue)
                if element.isEnabled { result.flags |= 2 }
                if element.isHittable { result.flags |= 4 }
                if element.isSelected { result.flags |= 8 }
                let frame = element.frame
                if valid(frame) {
                    result.frame = frame
                    if result.window.contains(frame) { result.flags |= 32 }
                    if min(frame.width, frame.height) >= 43.99 { result.flags |= 64 }
                    if app.frame.contains(frame) { result.flags |= 2048 }
                }
            }
        }
        if after || (result.buttons == 1 && result.buttonOwners == 1) {
            let first = destinationState(destination.0)
            let other = destinationState(destination.1, container: method == 2)
            result.primary = first.0
            result.secondary = other.0
            if first.1 { result.flags |= 256 }
            if other.1 { result.flags |= 512 }
        }
        return result
    }

    private func barrier(_ x: Observation) -> Int {
        if x.appState != Int(XCUIApplication.State.runningForeground.rawValue) || x.alerts != 0 { return 2 }
        if x.all != 1 || x.buttons != 1 || x.flags & 1 == 0 { return 3 }
        if x.owners != 1 || x.buttonOwners != 1 { return 4 }
        if x.flags & 2 == 0 { return 5 }
        if x.flags & 4 == 0 { return 6 }
        if x.flags & (16 | 32 | 2048) != (16 | 32 | 2048) { return 7 }
        if x.primary != 0 || x.secondary != 0 { return 8 }
        return 0
    }

    private func finish(_ code: Int, _ x: Observation) -> Int {
        emit(7, x, result: code)
        return code
    }

    func run() -> Int {
        let device = XCUIDevice.shared
        let original = device.orientation
        defer {
            app.terminate()
            if original.isLandscape || original.isPortrait { device.orientation = original }
        }
        device.orientation = .landscapeLeft
        app.launchArguments = [method <= 2 ? "-UITestDemoHome" : "-ClassicDemo",
                               "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
                               "-SpeechLocalMandarin", "NO"]
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"] = UUID().uuidString
        var sample = Observation()
        emit(0, sample)
        app.launch()
        let launched = app.wait(for: .runningForeground, timeout: 15)
        sample.appState = Int(app.state.rawValue)
        emit(1, sample)
        guard launched else { return finish(2, sample) }

        let deadline = now + 14
        var previous: Observation?
        for i in 0..<9 {
            emit(2, sample)
            sample = observe(after: false)
            let allowed = barrier(sample) == 0
            if let old = previous, allowed, old.frame == sample.frame, old.window == sample.window {
                sample.flags |= 128
            }
            emit(3, sample)
            if sample.flags & 128 != 0 { break }
            previous = allowed ? sample : nil
            if i == 8 || now >= deadline { break }
            RunLoop.current.run(until: Date().addingTimeInterval(i < 2 ? 0.25 : 0.65))
        }
        let failure = barrier(sample)
        guard failure == 0 else { return finish(failure, sample) }
        guard sample.flags & 128 != 0 else { return finish(9, sample) }
        let target = app.buttons.matching(identifier: identifier)
        let element = target.firstMatch
        guard app.state == .runningForeground, target.count == 1,
              element.exists, element.isEnabled, element.isHittable,
              element.frame == sample.frame else { return finish(9, sample) }
        let bigEnough = sample.flags & 64 != 0
        emit(4, sample)
        element.tap()
        emit(5, sample)

        let end = now + 12
        for i in 0..<7 {
            sample = observe(after: true)
            emit(6, sample)
            if sample.appState == Int(XCUIApplication.State.runningForeground.rawValue),
               sample.alerts == 0, sample.primary == 1, sample.secondary == 1,
               sample.flags & (256 | 512 | 1024) == (256 | 512 | 1024) {
                return finish(bigEnough ? 1 : 11, sample)
            }
            if i == 6 || now >= end { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.45))
        }
        return finish(10, sample)
    }
}
#endif
