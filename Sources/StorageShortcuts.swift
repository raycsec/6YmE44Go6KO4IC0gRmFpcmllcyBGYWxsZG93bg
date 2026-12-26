#if canImport(AppIntents) && os(iOS)
import AppIntents
import Foundation

// Both actions only open an app-owned workflow. Shortcuts never remove data,
// expose file contents or send save data to the system as an intent result.
struct ManageReaderStorage: AppIntent {
    static let title: LocalizedStringResource = "管理游戏存储"
    static let description = IntentDescription("打开此作品的存储管理，查看空间占用并选择清理项目。")
    static let openAppWhenRun = true
    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .foreground(.immediate) }
    #endif

    @MainActor
    func perform() async throws -> some IntentResult {
        StorageRequest.request([.caches, .models, .packages])
        return .result()
    }
}

struct ExportReaderSaves: AppIntent {
    static let title: LocalizedStringResource = "导出游戏存档"
    static let description = IntentDescription("打开存档导出页面，在游戏内选择保存位置。")
    static let openAppWhenRun = true
    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .foreground(.immediate) }
    #endif

    @MainActor
    func perform() async throws -> some IntentResult {
        StorageRequest.request([.saves])
        return .result()
    }
}

struct ReaderManagementShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ManageReaderStorage(),
            phrases: ["管理\(.applicationName)存储", "查看\(.applicationName)空间占用"],
            shortTitle: "管理游戏存储",
            systemImageName: "internaldrive"
        )
        AppShortcut(
            intent: ExportReaderSaves(),
            phrases: ["导出\(.applicationName)存档", "备份\(.applicationName)存档"],
            shortTitle: "导出存档",
            systemImageName: "square.and.arrow.up"
        )
    }
}
#endif
