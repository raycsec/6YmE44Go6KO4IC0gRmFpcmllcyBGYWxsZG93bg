#if canImport(CryptoKit)
import Foundation

/// Resource management selects an already available, pinned model file.
/// No network client or credentials are involved. Never treat this as a game
/// pack, touch saves, or switch the user's language and inference preferences.
enum DialogueModelImport {
    typealias Installer = DialogueModelInstaller
    enum Placement: Sendable { case app, group, embedded }
    struct Receipt: Sendable {
        let placement: Placement
        let reused: Bool
        var message:String {
            if placement == .embedded { return "已核验本应用的内置语音模型，无需另存副本。" }
            let scope = placement == .group ? "共享语音模型" : "本机语音模型"
            return (reused ? "已核验已有" : "已安装并核验") + scope
        }
    }

    struct Update: Sendable {
        let phase:Installer.Phase
        let completed:Int
        var fraction:Double { Double(completed)/Double(Installer.archiveSize) }
        var message:String {
            let action = phase == .checking ? "核验已有语音模型" : "导入并核验语音模型"
            return action + "  " + String(Int(fraction*100)) + "%"
        }
    }

    enum Failure: Error, LocalizedError {
        case unavailable, permission, notLocal, incompatible, incomplete, noSpace, cancelled
        var errorDescription: String? {
            switch self {
            case .unavailable: return "暂时无法访问本地语音模型目录。原有资源已保留。"
            case .permission: return "没有权限读取此模型或写入模型目录。请在「文件」中重新选择可访问的本机文件，原有模型已保留。"
            case .notLocal: return "请先在「文件」中将模型下载到本机，再导入 .ffmodel 文件。"
            case .incompatible: return "这份 .ffmodel 与当前语音引擎版本不匹配。已有模型和录音已保留。"
            case .incomplete: return "模型文件未通过完整性检查。原有资源已保留。"
            case .noSpace: return "本机空间不足。请留出约 2 GB 空间，再次选择同一模型可继续导入。"
            case .cancelled: return "已取消模型导入，原有资源已保留。"
            }
        }
    }

    static func accepts(_ url:URL) -> Bool {
        url.pathExtension.lowercased() == "ffmodel"
    }

    static func reason(_ error:Error) -> Failure {
        if let issue = error as? Failure { return issue }
        if let fault = error as? Installer.Failure {
            switch fault {
            case .cancelled: return .cancelled
            case .digest,.truncated: return .incomplete
            case .noSpace: return .noSpace
            case .invalid: return .incompatible
            }
        }
        let cause = error as NSError
        if (cause.domain == NSCocoaErrorDomain && cause.code == CocoaError.fileWriteOutOfSpace.rawValue)
            || (cause.domain == NSPOSIXErrorDomain && cause.code == Int(POSIXErrorCode.ENOSPC.rawValue)) {
            return .noSpace
        }
        if (cause.domain == NSCocoaErrorDomain &&
              [CocoaError.fileReadNoPermission.rawValue,CocoaError.fileWriteNoPermission.rawValue].contains(cause.code))
            || (cause.domain == NSPOSIXErrorDomain &&
              [Int(POSIXErrorCode.EACCES.rawValue),Int(POSIXErrorCode.EPERM.rawValue)].contains(cause.code))
            || (cause.domain == NSURLErrorDomain && cause.code == URLError.noPermissionsToReadFile.rawValue) {
            return .permission
        }
        if cause.domain == NSURLErrorDomain { return .notLocal }
        return .unavailable
    }

    /// Invoke on a utility task. The source is opened read-only and can be
    /// deleted by its owner after publication. No second archive is retained.
    static func install(_ url:URL, group:SharedModelStore? = SharedModelStore.application(),
                        personalRoot:URL? = SharedModelStore.personalRoot(),
                        bundled:BundledDialogueModel = .application,
                        cancelled:()->Bool, progress:(Update)->Void) throws -> Receipt {
        do {
            guard !cancelled() else { throw Failure.cancelled }
            guard url.isFileURL else { throw Failure.notLocal }
            guard accepts(url) else { throw Failure.incompatible }
            #if os(iOS) || os(macOS)
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            if try url.resourceValues(forKeys:[.ubiquitousItemDownloadingStatusKey])
                .ubiquitousItemDownloadingStatus == .notDownloaded { throw Failure.notLocal }
            #endif
            let stat = try url.resourceValues(forKeys:[.isSymbolicLinkKey,.isRegularFileKey,.fileSizeKey])
            guard stat.isRegularFile == true, stat.isSymbolicLink != true else { throw Failure.incompatible }
            // Two revisions have the same byte count. Check the complete
            // header before distinguishing an incompatible file from a short copy.
            let expected=DialogueWeights.header
            guard let size=stat.fileSize,size>=expected.count else { throw Failure.incomplete }
            do {
                let file=try FileHandle(forReadingFrom:url)
                defer { try? file.close() }
                guard let header=try file.read(upToCount:expected.count),
                      header.count==expected.count else { throw Failure.incomplete }
                guard header==expected else { throw Failure.incompatible }
            }
            guard size==Installer.archiveSize else { throw Failure.incomplete }
            guard !cancelled() else { throw Failure.cancelled }
            var last = -1
            var step:Installer.Phase?
            func report(_ phase:Installer.Phase,_ count:Int) {
                let percent = count*100/Installer.archiveSize
                guard last != percent || step != phase else { return }
                last = percent
                step = phase
                progress(Update(phase:phase,completed:count))
            }
            let receipt = try VoiceCacheFiles.attempt { () throws -> Receipt in
                // This installer accepts exactly one model revision. Selecting
                // its archive must not duplicate a healthy, signed installation.
                if let root=bundled.location() {
                    let healthy=(try? Installer.verified(root,progress:report,cancelled:cancelled)) == true
                    guard !cancelled() else { throw Failure.cancelled }
                    if healthy { return Receipt(placement:.embedded,reused:true) }
                }
                let store: SharedModelStore
                if let group { store = group }
                else if let personalRoot, let personal = try SharedModelStore.personal(at:personalRoot,create:true) {
                    store = personal
                } else { throw Failure.unavailable }
                let previous = store.published()
                let result = try store.open(archive:url,progress:report,cancelled:cancelled)
                guard let result else { throw Failure.unavailable }
                return Receipt(placement:group == nil ? .app : .group,reused:result == previous)
            }
            guard let receipt else { throw Failure.unavailable }
            return receipt
        } catch {
            throw reason(error)
        }
    }
}

extension SpeechWorkshop.Availability {
    var importHint:String {
        switch self {
        case .off: return EmbeddedSpeech.required
            ? "在系统设置中开启「本地中文语音」。旁白语言可单独选择，缺少录音时也能生成日语旁白。"
            : "在系统设置中开启「本地中文试配」，再在游戏中选择中文配音。"
        case .unsupported: return "本地试配需要 iOS 18 或更新系统。仍可导入中文录音。"
        case .absent: return EmbeddedSpeech.required
            ? "应用内的语音模型不完整，仍可播放已有录音。" : "未找到本地语音模型。中文录音仍可直接使用。"
        case .detected: return "已找到语音模型。首次试配时会核验文件。"
        case .checking: return "正在准备本地语音模型。"
        case .ready: return "本地语音模型已就绪。导入的中文录音优先。"
        case .constrained: return "设备过热或处于低电量模式，暂缓试配。"
        case .invalid: return EmbeddedSpeech.required
            ? "应用内的语音模型未通过核验，仍可播放已有录音。" : "模型未通过校验，请重新导入完整文件。"
        case .storage: return EmbeddedSpeech.required
            ? "空间不足，清理后可重试。" : "可用空间不足。清理后重试，未完成的模型可继续导入。"
        case .pressure: return "可用内存不足，稍后自动重试。"
        case .loadFailure: return "本地试配暂时不可用，已有录音仍可使用。"
        }
    }
}
#endif
