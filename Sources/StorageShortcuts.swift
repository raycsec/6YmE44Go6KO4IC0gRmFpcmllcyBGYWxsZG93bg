#if canImport(AppIntents) && os(iOS)
import AppIntents
import Foundation

// These actions only open an app-owned workflow. Shortcuts never remove data,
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
        ReaderStorageDestination.manage.open()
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
        ReaderStorageDestination.export.open()
        return .result()
    }
}

enum ReaderFolderChoice: String, AppEnum {
    case models, cache, scripts, saves

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "文件位置"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .models: "模型文件夹",
        .cache: "缓存管理",
        .scripts: "导入脚本文件夹",
        .saves: "存档文件夹"
    ]

    var destination: ReaderStorageDestination {
        switch self {
        case .models: return .files(.models)
        case .cache: return .cache
        case .scripts: return .files(.scripts)
        case .saves: return .files(.saves)
        }
    }
}

struct OpenReaderFolder: AppIntent {
    static let title: LocalizedStringResource = "打开游戏目录"
    static let description = IntentDescription("在「文件」中浏览交换目录。私有缓存只在游戏内管理。")
    static let openAppWhenRun = true
    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .foreground(.immediate) }
    #endif

    @Parameter(title: "文件位置") var location: ReaderFolderChoice

    @MainActor
    func perform() async throws -> some IntentResult {
        location.destination.open()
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
