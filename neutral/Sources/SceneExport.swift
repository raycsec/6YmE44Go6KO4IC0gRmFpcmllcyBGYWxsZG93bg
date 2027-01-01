import Foundation
import Photos
import UniformTypeIdentifiers

enum ArtworkError: LocalizedError {
    case empty, render, denied, tooLarge
    var errorDescription: String? {
        switch self {
        case .empty: return "当前没有可保存的场景图。"
        case .render: return "场景图层没有完整载入，未保存图片。"
        case .tooLarge: return "整图尺寸或预计内存占用超出安全范围，未降采样或保存。"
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
    // A foreground folder refresh can change the bytes behind a displayed key.
    // Reject only new requests. A photo already awaiting permission finishes
    // with its captured data and its original delivery token.
    var pendingArtworkRead:Bool {
        guard let paths, paths.usesFolder else { return false }
        return preparingArtwork(at:paths.contentRoots)
    }

    func artworkSaveReady() -> Bool {
        guard pendingArtworkRead else { return true }
        showNote(prefs.subtitles.ui("正在更新画面，请稍后再存图。","画像の更新後にもう一度保存してください。"))
        return false
    }

    func exportOriginal(_ gallery: FrameSpec? = nil, sourceCanvas: CanvasSpec? = nil,
                        surface: PhotoSurface? = nil) {
        guard !exporting, let paths else { return }
        guard artworkSaveReady() else { return }
        // Capture before stopping skip: changing pace can expose a different
        // layer or resume the next insert. A gallery never borrows a story movie.
        let scene = gallery ?? activeFrame
        let motion = gallery == nil && sceneFilmVisible ? sceneFilm : nil
        let moment = motion.flatMap { sceneFilmClock.moment(for:$0, media:paths) }
        let overlay = moment == nil ? nil : sceneFilmOverlay
        let plan = RenderPlan(scene, canvas: sourceCanvas ?? canvas)
        let options = renderer
        if motion != nil && moment == nil {
            showNote("动画正在载入，请稍后再保存。")
            return
        }
        guard moment != nil || !plan.items.isEmpty else { showNote(ArtworkError.empty.localizedDescription); return }
        guard PhotoAdmission.begin() else { showNote("另一个窗口正在保存图片，请稍后再试。"); return }
        pauseForPicture()
        let origin=photoOrigin(surface)
        exporting = true
        Task {
            defer { exporting = false; PhotoAdmission.finish() }
            do {
                let data: Data
                if let moment, let overlay {
                    if options.freshCapture {
                        data = try await Compositor.export.moviePNG(moment,foreground:overlay,media:paths,
                                                                    canvas:plan.canvas,freshCapture:true)
                    } else {
                        data = try await Compositor.export.moviePNG(moment,foreground:overlay,media:paths,canvas:plan.canvas)
                    }
                } else if options.freshCapture {
                    data = try await Compositor.export.png(plan,media:paths,freshCapture:true)
                } else {
                    data = try await Compositor.export.png(plan, media: paths)
                }
                try Task.checkCancellation()
                guard let output = ExportGrid.pngSize(data) else { throw ArtworkError.render }
                // The request may have queued behind another decode before
                // acquiring its first file revision. Do not commit a new file
                // under the previous display. From add() on, bytes are fixed.
                guard !pendingArtworkRead else { throw ArtworkError.render }
                try await AlbumWriter.add(data)
                #if targetEnvironment(simulator)
                if ProcessInfo.processInfo.arguments.contains("-PhotoProof") {
                    let reference = paths.packaged.appendingPathComponent("reference.png")
                    guard try InterfaceDemo.samePixels(data,reference:reference) else { throw ArtworkError.render }
                    lastExportCheck = hidden ? "clean-hidden" : "clean-visible"
                }
                #endif
                guard photoOrigin(surface) == origin else { return }
                showPhotoNote("已存入相册 · \(output.width) × \(output.height) PNG",
                              origin:origin,surface:surface,saved:true)
            } catch { if photoOrigin(surface) == origin { showPhotoNote(error.localizedDescription,origin:origin,surface:surface) } }
        }
    }
}
