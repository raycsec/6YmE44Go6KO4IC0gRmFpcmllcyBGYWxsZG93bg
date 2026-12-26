import SwiftUI

/// A single indicator on the active Auto button. Sampling happens in the leaf
/// view and stops with it, so the story, textures and settings never refresh
/// merely because the voice clock advanced.
@MainActor
struct AutomaticMeter: ViewModifier {
    @EnvironmentObject private var shelf: Shelf
    @Environment(\.scenePhase) private var scenePhase
    @State private var progress: Shelf.AutomaticProgress?
    let enabled: Bool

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
                        rail(progress).padding(.horizontal,5).padding(.bottom,5)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .accessibilityValue(progress.map(description) ?? "正在准备")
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
            let width = proxy.size.width
            let known = state.fraction != nil
            let fraction = CGFloat(state.fraction ?? 0.28)
            let tint = state.muted ? Antique.ivory : Antique.gilt
            ZStack(alignment:.leading) {
                Capsule().fill(Color.black.opacity(0.62))
                Capsule().fill(tint).frame(width:max(0,width * fraction))
                    .offset(x: known ? 0 : width * (1-fraction)/2)
            }
        }
        .frame(height:3)
    }

    private func description(_ state: Shelf.AutomaticProgress) -> String {
        var parts = [String]()
        switch state.phase {
        case .preparing: parts.append("准备中")
        case .synthesizing: parts.append("生成配音中")
        case .voice: parts.append(state.language?.label ?? "配音")
        case .reveal: parts.append("显示台词")
        case .delay: parts.append("等待翻页")
        case .paused: parts.append("已暂停")
        }
        if state.muted { parts.append("静音") }
        if state.pageCount > 1 { parts.append("第 \(state.textPage) 页，共 \(state.pageCount) 页") }
        if let remaining = state.remaining, remaining.isFinite {
            parts.append(String(format:"剩余 %.1f 秒",remaining))
        }
        return parts.joined(separator:"，")
    }
}
