#if os(iOS) && targetEnvironment(simulator)
import Foundation
import UIKit
import XCTest

/// The only external action allowed is a tap on the system Cancel button.
/// An unseen, ambiguous or disabled control fails the test.
final class DocumentCancel137: XCTestCase {
    private enum Stop: Error { case wrongState }
    @MainActor private func wait(_ phase:Int, _ test:()->Bool) throws {
        let end=ProcessInfo.processInfo.systemUptime+22
        var hits=0
        repeat {
            hits=test() ? hits+1 : 0
            if hits==2 { return }
            RunLoop.current.run(until:Date().addingTimeInterval(0.14))
        } while ProcessInfo.processInfo.systemUptime<end
        XCTFail("DOC137 phase \(phase)")
        throw Stop.wrongState
    }
    @MainActor private func control(_ app:XCUIApplication,_ name:String)->XCUIElementQuery {
        app.descendants(matching:.any).matching(identifier:name)
    }
    @MainActor private func tap(_ app:XCUIApplication,_ name:String,_ phase:Int) throws {
        guard ["start","next-line","reader-menu","return-home","confirm","chapters","manage-works",
               "export-saves","import-saves","storage-confirm"].contains(name) else { throw Stop.wrongState }
        let query=control(app,name)
        try wait(phase) {
            query.count==1 && query.firstMatch.exists && query.firstMatch.isEnabled &&
            query.firstMatch.isHittable && !query.firstMatch.frame.isEmpty && app.alerts.count==0
        }
        guard query.count==1, query.firstMatch.identifier==name, query.firstMatch.isHittable,
              query.firstMatch.isEnabled else { throw Stop.wrongState }
        query.firstMatch.tap()
    }
    @MainActor private func launch(_ flag:String) -> XCUIApplication {
        continueAfterFailure=false
        XCUIDevice.shared.orientation = .landscapeLeft
        let app=XCUIApplication()
        app.launchArguments=["-SessionCheck",flag,"-SpeechLocalMandarin","NO",
                             "-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"]=UUID().uuidString
        app.launch()
        return app
    }
    @MainActor private func titleWithNewSlot(_ app:XCUIApplication) throws {
        for (i,key) in ["start","next-line","reader-menu","return-home","confirm"].enumerated() {
            try tap(app,key,10+i)
        }
        try wait(15) { self.control(app,"chapters").count==1 &&
            self.control(app,"chapters").firstMatch.isHittable && self.mark(app,"0.0.0.0.0") }
    }
    @MainActor private func manager(_ app:XCUIApplication) throws {
        try titleWithNewSlot(app)
        try tap(app,"chapters",16)
        try tap(app,"manage-works",17)
        try wait(18) {
            self.control(app,"import-saves").count==1 && self.control(app,"export-saves").count==1 &&
            self.control(app,"import-saves").firstMatch.isHittable &&
            self.control(app,"export-saves").firstMatch.isHittable && self.cancels(app).count==0
        }
    }
    @MainActor private func mark(_ app:XCUIApplication,_ expected:String) -> Bool {
        let query=control(app,"document-137-state")
        return query.count==1 && query.firstMatch.label==expected
    }
    @MainActor private func cancels(_ app:XCUIApplication) -> XCUIElementQuery {
        app.buttons.matching(NSPredicate(format:"label IN %@ AND identifier != %@",
                                         ["取消","Cancel"] as NSArray,"storage-cancel"))
    }
    @MainActor private func cancelSystemPanel(_ app:XCUIApplication,_ phase:Int) throws {
        let q=cancels(app)
        try wait(phase) {
            q.count==1 && q.firstMatch.isEnabled && q.firstMatch.isHittable &&
            self.control(app,"storage-cancel").count==0 &&
            self.control(app,"storage-confirm").count==0 && app.alerts.count==0
        }
        let button=q.firstMatch
        guard q.count==1, ["取消","Cancel"].contains(button.label), button.identifier != "storage-cancel",
              button.isEnabled, button.isHittable else { throw Stop.wrongState }
        button.tap()
    }
    @MainActor func testManagementExportGoesToTemporaryProfile() throws {
        let app=launch("-D137Fixed")
        defer { app.terminate() }
        try manager(app)
        let report=control(app,"files-report")
        var previous=""
        for n in 1...2 {
            try tap(app,"export-saves",20+n)
            try wait(22+n) {
                guard report.count==1 else { return false }
                let value=report.firstMatch.label
                return value.hasPrefix("已导出至游戏数据／") && value.hasSuffix(".vnsave") &&
                    value != previous && self.mark(app,"0.0.0.0.\(n)") &&
                    self.control(app,"export-saves").firstMatch.isHittable && self.cancels(app).count==0
            }
            previous=report.firstMatch.label
        }
    }
    @MainActor func testManagementImportOpensCancelsAndReopens() throws {
        let app=launch("-D137Import")
        defer { app.terminate() }
        try manager(app)
        let report=control(app,"files-report")
        try wait(30) { report.count==1 }
        let original=report.firstMatch.label
        for n in 1...2 {
            try tap(app,"import-saves",30+n)
            try cancelSystemPanel(app,32+n)
            try wait(34+n) {
                self.mark(app,"\(n).\(n).0.0.0") && self.cancels(app).count==0 &&
                self.control(app,"import-saves").firstMatch.isHittable &&
                report.count==1 && report.firstMatch.label==original && app.alerts.count==0
            }
        }
    }
    @MainActor func testSettingsSlotsOnlyCancelResetsOnReturn() throws {
        let app=launch("-D137Settings")
        defer { app.terminate() }
        try titleWithNewSlot(app)
        for n in 1...2 {
            XCUIDevice.shared.press(.home)
            try wait(40+n) { app.state == .runningBackground || app.state == .runningBackgroundSuspended }
            app.activate()
            try wait(42+n) {
                self.control(app,"storage-saves").count==1 && self.control(app,"storage-confirm").count==1 &&
                self.control(app,"storage-confirm").firstMatch.label=="选择保存位置" &&
                self.control(app,"storage-cancel").count==1 && self.cancels(app).count==0
            }
            try tap(app,"storage-confirm",44+n)
            try cancelSystemPanel(app,46+n)
            try wait(48+n) {
                self.mark(app,"0.0.\(n).\(n).0") && self.control(app,"storage-confirm").count==0 &&
                self.control(app,"storage-close").count==0 && self.cancels(app).count==0 &&
                self.control(app,"chapters").firstMatch.isHittable && app.alerts.count==0
            }
        }
    }
}
#endif
