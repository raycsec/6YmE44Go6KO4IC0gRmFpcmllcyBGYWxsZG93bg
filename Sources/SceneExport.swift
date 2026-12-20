import Foundation
import Photos
import UniformTypeIdentifiers

enum ArtworkError: LocalizedError {
    case empty, render, denied
    var errorDescription: String? {
        switch self {
        case .empty: return "当前没有可保存的场景图。"
        case .render: return "场景图层没有完整载入，未保存图片。"
        case .denied: return "请在系统设置中允许本应用仅添加照片，再点「存图」。"
        }
    }
}

/// Only a deliberate save or long press reaches Photos. Never enumerate the photo library.
enum AlbumWriter {
    static func add(_ png: Data) async throws {
        var status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if status == .notDetermined {
            status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        }
        guard status == .authorized || status == .limited else { throw ArtworkError.denied }
        try await PHPhotoLibrary.shared().performChanges {
            let asset = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions()
            options.uniformTypeIdentifier = UTType.png.identifier
            options.originalFilename = "Scene-\(UUID().uuidString).png"
            asset.addResource(with: .photo, data: png, options: options)
        }
    }
}

extension Shelf {
    func exportOriginal(_ gallery: FrameSpec? = nil) {
        guard !exporting, let paths else { return }
        stopPace()
        let scene = gallery ?? FrameSpec(line, flags: engine?.cursor.flags ?? [:])
        let plan = RenderPlan(scene, canvas: canvas)
        guard !plan.items.isEmpty else { showNote(ArtworkError.empty.localizedDescription); return }
        exporting = true
        Task {
            defer { exporting = false }
            do {
                let data = try await Compositor.shared.png(plan, media: paths)
                try await AlbumWriter.add(data)
                haptic()
                showNote("已存入相册 · \(plan.canvas.width) × \(plan.canvas.height) PNG")
            } catch { showNote(error.localizedDescription) }
        }
    }
}
