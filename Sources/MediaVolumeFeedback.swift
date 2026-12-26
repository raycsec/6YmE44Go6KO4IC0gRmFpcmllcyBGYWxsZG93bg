import SwiftUI
import AVFoundation
import Combine

/// Layout metadata belongs to the visible media stage. No global window or
/// screen-size lookup: window resizing, Split View and safe areas are local.
private struct VolumeRegion {
    let bounds: Anchor<CGRect>
    let picture: CGRect
    let reserved: [CGRect]
    let hidden: Bool
}

private enum VolumeRegionKey: PreferenceKey {
    static var defaultValue: VolumeRegion? { nil }
    static func reduce(value:inout VolumeRegion?,nextValue:()->VolumeRegion?) {
        if let next = nextValue() { value = next }
    }
}

extension View {
    func volumeRegion(picture:CGRect, reserved:[CGRect], hidden:Bool = false,
                      active:Bool = true) -> some View {
        anchorPreference(key:VolumeRegionKey.self,value:.bounds) { bounds in
            active ? VolumeRegion(bounds:bounds,picture:picture,reserved:reserved,hidden:hidden) : nil
        }
    }
}

struct MediaVolumeFeedback: ViewModifier {
    func body(content: Content) -> some View {
        content.overlayPreferenceValue(VolumeRegionKey.self) { region in
            VolumeFeedbackHost(region:region)
                .allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

/// Repaint only this small overlay as keys repeat. Publish to Shelf on a
/// mute boundary, never on each drag increment. No extra tap surface.
@MainActor
private struct VolumeFeedbackHost: View {
    @EnvironmentObject private var shelf: Shelf
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @State private var level: Float?
    @State private var visible = false
    @State private var expiry: Task<Void,Never>?
    let region: VolumeRegion?

    private var eligible: Bool {
        phase == .active && shelf.foreground && !shelf.exporting && !shelf.loading &&
        shelf.progress == nil && shelf.note == nil && !shelf.hidden && region?.hidden != true &&
        shelf.panel != .settings && shelf.panel != .speakers && shelf.panel != .bookmarks &&
        shelf.panel != .library && shelf.panel != .manage && !shelf.resumePrompt && !shelf.stopped
    }
    private var motion: Bool { !reduceMotion && !shelf.prefs.reducedMotion }

    var body: some View {
        GeometryReader { proxy in
            if eligible, visible, let level, let slot = placement(proxy) {
                Meter(level:level,ink:VolumeInk(shelf.index?.story.theme),slot:slot)
                    .frame(width:slot.rect.width,height:slot.rect.height)
                    .position(x:slot.rect.midX,y:slot.rect.midY)
                    .transition(.opacity)
            }
        }
        .onReceive(AVAudioSession.sharedInstance().publisher(for:\.outputVolume)
            .removeDuplicates().receive(on:DispatchQueue.main)) { update($0,show:true) }
        .onChange(of:phase) { _ in
            reset()
            update(AVAudioSession.sharedInstance().outputVolume,show:false)
        }
        .onChange(of:eligible) { if !$0 { reset() } }
        .onChange(of:shelf.panel) { _ in reset() }
        .onDisappear { reset() }
    }

    private func placement(_ proxy: GeometryProxy) -> VolumeMeterBounds? {
        let safe = proxy.safeAreaInsets
        let bounds = CGRect(x:safe.leading,y:safe.top,
                            width:max(0,proxy.size.width-safe.leading-safe.trailing),
                            height:max(0,proxy.size.height-safe.top-safe.bottom))
        if let region {
            let origin = proxy[region.bounds].origin
            func atWindow(_ r:CGRect) -> CGRect { r.offsetBy(dx:origin.x,dy:origin.y) }
            return VolumeMeterBounds.fit(in:bounds,picture:atWindow(region.picture),
                                         reserved:region.reserved.map(atWindow))
        }
        // In editors and modals let the system provide its own feedback.
        guard shelf.panel == nil, shelf.engine != nil else { return nil }
        return VolumeMeterBounds.fit(in:bounds,picture:bounds,reserved:[])
    }

    private func update(_ value:Float,show:Bool) {
        guard value.isFinite else { return }
        let next = min(1,max(0,value))
        if shelf.systemOutputMuted != (next == 0) { shelf.systemOutputMuted = next == 0 }
        guard level != next else { return }
        let previous = level
        level = next
        guard previous != nil, show, eligible else { return }
        expiry?.cancel()
        withAnimation(motion ? .easeOut(duration:0.12) : nil) { visible = true }
        expiry = Task { @MainActor in
            do { try await Task.sleep(nanoseconds:1_180_000_000) } catch { return }
            guard !Task.isCancelled else { return }
            withAnimation(motion ? .easeIn(duration:0.23) : nil) { visible = false }
            expiry = nil
        }
    }

    private func reset() {
        expiry?.cancel()
        expiry = nil
        visible = false
    }
}

private struct Meter: View {
    let level: Float
    let ink: VolumeInk
    let slot: VolumeMeterBounds
    private var icon: some View {
        Image(systemName:level <= 0 ? "speaker.slash.fill" :
                (level < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.2.fill"))
            .font(.system(size:12,weight:.medium)).frame(width:16,height:16)
    }
    var body: some View {
        Group {
            if slot.vertical {
                VStack(spacing:7) { track.frame(width:4); icon }.padding(.vertical,8)
            } else {
                HStack(spacing:7) {
                    icon
                    track.frame(height:4)
                    Text("\(Int((level*100).rounded()))").font(.system(size:12,weight:.medium))
                        .monospacedDigit().frame(width:24)
                }.padding(.horizontal,8)
            }
        }
        .foregroundColor(ink.tint)
        .frame(maxWidth:.infinity,maxHeight:.infinity)
        .background(ink.plate.opacity(slot.overPicture ? 0.84 : 0.96))
        .overlay(Rectangle().strokeBorder(ink.tint.opacity(0.56),lineWidth:1))
    }
    private var track: some View {
        GeometryReader { proxy in
            ZStack(alignment:.bottomLeading) {
                Rectangle().fill(ink.tint.opacity(0.22))
                Rectangle().fill(ink.tint)
                    .frame(width:proxy.size.width * (slot.vertical ? 1 : CGFloat(level)),
                           height:proxy.size.height * (slot.vertical ? CGFloat(level) : 1))
            }
        }
    }
}
