import SwiftUI

/// A single indicator on the active Auto button. Sampling happens in the leaf
/// view and stops with it, so the story, textures and settings never refresh
/// merely because the voice clock advanced.
@MainActor
struct AutomaticMeter: ViewModifier {
    private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
    @EnvironmentObject private var shelf: Shelf
    @Environment(\.scenePhase) private var scenePhase
    @State private var progress: Shelf.AutomaticProgress?
    let enabled: Bool
    /// Reserve room inside the existing button. Its frame and hit target stay fixed.
    static let labelInset: CGFloat = 12

    private var active: Bool {
        enabled && scenePhase == .active && shelf.foreground && shelf.pace == .automatic &&
        shelf.panel == nil && !shelf.hidden && !shelf.stopped
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if active {
            content
                .overlay(alignment:.bottom) {
                    if let progress {
                        rail(progress).padding(.horizontal,4).padding(.bottom,3)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .accessibilityValue(progress.map(description) ?? uiLanguage.ui("正在准备"))
                .task(id:shelf.page) {
                    progress = nil
                    while !Task.isCancelled {
                        let next = await shelf.automaticProgress()
                        guard !Task.isCancelled else { return }
                        if progress != next { progress = next }
                        do { try await Task.sleep(nanoseconds:125_000_000) } catch { return }
                    }
                }
                .onDisappear { progress = nil }
        } else { content }
    }

    private func rail(_ state: Shelf.AutomaticProgress) -> some View {
        GeometryReader { proxy in
            let width = max(0,proxy.size.width)
            let tint = state.muted ? Antique.ivory : Antique.gilt
            VStack(spacing:0) {
                if let text=caption(state,width:width) {
                    Text(text)
                        .font(.system(size:10,weight:.semibold)).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.86)
                        .foregroundColor(Antique.ivory)
                        .frame(width:width,height:11)
                        .background(Color.black.opacity(0.60),in:RoundedRectangle(cornerRadius:2))
                }
                ZStack(alignment:.leading) {
                    Capsule().fill(Color.black.opacity(0.68))
                    if let fraction=state.fraction {
                        Capsule().fill(tint).frame(width:width * CGFloat(fraction))
                    } else {
                        // A neutral marker, never a made-up completion percentage.
                        Circle().fill(tint).frame(width:2,height:2).frame(width:width)
                    }
                }
                .frame(width:width,height:2)
            }
            .frame(width:width,height:13,alignment:.bottom)
            .clipped()
        }
        .frame(height:13)
    }

    /// Make the fit decision from maximum digit counts, not the current
    /// percentage or page, so the label never changes tier mid-line.
    private func caption(_ state: Shelf.AutomaticProgress, width: CGFloat) -> String? {
        guard width.isFinite, width >= 32 else { return nil }
        let phase: String
        switch state.phase {
        case .preparing: phase=uiLanguage.ui("准备")
        case .synthesizing: phase="生成"
        case .voice: phase=state.language == .zh ? uiLanguage.ui("中文") : state.language == .ja ? uiLanguage.ui("日语") : uiLanguage.ui("配音")
        case .reveal: phase=uiLanguage.ui("台词")
        case .delay: phase=uiLanguage.ui("等待")
        case .paused: phase=uiLanguage.ui("暂停")
        }
        let words=state.muted ? uiLanguage.ui("静音") : phase
        var tag=words.replacingOccurrences(of:"\n",with:"/")
        let multi=state.pageCount>1
        let page="\(state.textPage)/\(state.pageCount)"
        let pageWidth=CGFloat(String(state.pageCount).count * 2 + 1) * 6
        let reserved:CGFloat=multi ? 4+pageWidth : 0
        if width < 24+reserved { return width >= pageWidth ? page : nil }
        // Never put page or progress on a second, clipped line. Retain the
        // full state for VoiceOver even if only a small status mark fits.
        if width < max(24,CGFloat(tag.count)*10)+reserved {
            if state.muted { tag="音×" }
            else {
                switch state.phase {
                case .preparing, .delay: tag="…"
                case .synthesizing: tag="生成"
                case .voice: tag=state.language == .zh ? "中":state.language == .ja ? "日":"音"
                case .reveal: tag="文"
                case .paused: tag="Ⅱ"
                }
            }
        }
        let compactWidth=max(24,CGFloat(tag.count)*10)+reserved
        let pages=multi ? " " + page : ""
        guard width >= compactWidth + 36, let position=state.fraction, position.isFinite else {
            return tag + pages
        }
        return tag + " \(Int(min(1,max(0,position))*100))%" + pages
    }

    private func description(_ state: Shelf.AutomaticProgress) -> String {
        uiLanguage.paired { language in
            var parts = [String]()
            switch state.phase {
            case .preparing: parts.append(language.ui("准备中"))
            case .synthesizing: parts.append(language.ui("生成配音中"))
            case .voice: parts.append(language.ui(state.language?.label ?? "配音"))
            case .reveal: parts.append(language.ui("显示台词"))
            case .delay: parts.append(language.ui("等待翻页"))
            case .paused: parts.append(language.ui("已暂停"))
            }
            if state.muted { parts.append(language.ui("静音")) }
            if state.pageCount > 1 { parts.append(language.ui("第 \(state.textPage) 页，共 \(state.pageCount) 页", "\(state.textPage)ページ目、全\(state.pageCount)ページ")) }
            if let remaining = state.remaining, remaining.isFinite {
                parts.append(language.uiFormat("剩余 %.1f 秒",remaining))
            }
            return parts.joined(separator:language == .ja ? "、":"，")
        }
    }
}
