import SwiftUI
import AVFoundation
import Combine

/// Layout metadata belongs to the visible media stage. No global window or
/// screen-size lookup: window resizing, Split View and safe areas are local.
enum VolumeSurface { case image, settingsTabs }

private struct VolumeRegion {
    let surface: VolumeSurface
    let bounds: Anchor<CGRect>
    let picture: CGRect
    let reserved: [CGRect]
    let folded: [CGRect]
    var hidden: Bool
    var viewport:Anchor<CGRect>? = nil
}

/// The reader and its side controls are siblings. Keep the actual
/// in-picture button and caption bounds even if the rail is reported last.
private struct CounterRegion {
    let bounds:Anchor<CGRect>
    let feed:ReaderCounterFeed
}

private struct VolumeLayout {
    var stage:VolumeRegion?
    var counter:CounterRegion?
    var exclusions:[Anchor<CGRect>] = []
}

private enum VolumeRegionKey: PreferenceKey {
    static var defaultValue: VolumeLayout { VolumeLayout() }
    static func reduce(value:inout VolumeLayout,nextValue:()->VolumeLayout) {
        let next=nextValue()
        if let stage=next.stage { value.stage=stage }
        if let stream=next.counter { value.counter=stream }
        value.exclusions.append(contentsOf:next.exclusions)
    }
}

extension View {
    func readerCounter(_ feed:ReaderCounterFeed, active:Bool) -> some View {
        anchorPreference(key:VolumeRegionKey.self,value:.bounds) { bounds in
            VolumeLayout(counter:active ? CounterRegion(bounds:bounds,feed:feed) : nil)
        }
    }

    func panelVolumeViewport() -> some View {
        transformAnchorPreference(key:VolumeRegionKey.self,value:.bounds) { region,frame in
            region.stage?.viewport=frame
        }
    }

    // Suppress the covered page only. A visible picture above it may
    // supply its own region, with a different set of controls.
    func coverVolumeRegion(_ covered:Bool) -> some View {
        transformPreference(VolumeRegionKey.self) { layout in
            if covered { layout.stage?.hidden=true }
        }
    }

    func reserveVolumeArea(_ active:Bool) -> some View {
        anchorPreference(key:VolumeRegionKey.self,value:.bounds) { anchor in
            VolumeLayout(exclusions:active ? [anchor]:[])
        }
    }

    func volumeRegion(picture:CGRect, reserved:[CGRect], hidden:Bool = false,
                      active:Bool = true,surface:VolumeSurface = .image,folded:[CGRect] = []) -> some View {
        anchorPreference(key:VolumeRegionKey.self,value:.bounds) { bounds in
            VolumeLayout(stage:active ? VolumeRegion(surface:surface,bounds:bounds,picture:picture,
                                                    reserved:reserved,folded:folded,hidden:hidden) : nil)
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
    let diagnostic:CounterRegion?
    let exclusions:[Anchor<CGRect>]

    init(region:VolumeLayout) {
        self.region=region.stage
        diagnostic=region.counter
        exclusions=region.exclusions
    }

    private var eligible: Bool {
        guard phase == .active, shelf.foreground, !shelf.exporting, !shelf.loading,
              shelf.progress == nil, shelf.alert == nil, !shelf.blocksVolumeFeedback, region?.hidden != true else { return false }
        if shelf.panel == .settings || shelf.panel == .speakers { return region != nil }
        guard !shelf.resumePrompt, !shelf.hidden else { return false }
        return region != nil || (shelf.panel == nil && !shelf.stopped)
    }
    private var motion: Bool { !reduceMotion && !shelf.prefs.reducedMotion }

    var body: some View {
        GeometryReader { proxy in
            let blocked=exclusions.map { proxy[$0] }
            let frame=counterFrame(proxy,blocked:blocked)
            if let frame, let diagnostic {
                PerformanceStrip(feed:diagnostic.feed,items:shelf.renderer.hudOptions,width:frame.width)
                    .frame(width:frame.width,height:frame.height,alignment:.trailing)
                    .position(x:frame.midX,y:frame.midY)
            }
            if eligible, visible, let level {
                let ink = VolumeInk(shelf.index?.story.theme)
                if let region, region.surface == .settingsTabs {
                    if let bounds=track(region,proxy) {
                    Capsule().fill(ink.plate.opacity(0.94))
                        .overlay(alignment:.leading) {
                            Capsule().fill(ink.tint).frame(width:max(0,bounds.width)*CGFloat(level))
                        }
                        .frame(width:max(0,bounds.width),height:4)
                        .position(x:bounds.midX,y:bounds.midY)
                        .transition(.opacity)
                    }
                } else if let slot = placement(proxy,blocked:blocked+(frame.map { [$0] } ?? [])) {
                    let movement = AnyTransition.offset(x:slot.vertical ? -4:0, y:slot.vertical ? 0:-4)
                    Meter(level:level,ink:ink,slot:slot,compact:!slot.vertical && slot.rect.width < 96)
                        .frame(width:slot.rect.width,height:slot.rect.height)
                        .position(x:slot.rect.midX,y:slot.rect.midY)
                        .transition(motion ? movement.combined(with:.opacity) : .opacity)
                }
            }
        }
        .onReceive(MediaOutputLevel.shared.$level) { value in
            if let value { update(value,show:true) }
        }
        .onChange(of:phase) { _ in
            MediaOutputLevel.shared.refresh()
            reset()
            if let value=MediaOutputLevel.shared.level { update(value,show:false) }
        }
        .onChange(of:eligible) { if !$0 { reset() } }
        .onChange(of:shelf.panel) { _ in reset() }
        .onDisappear { reset() }
    }

    private func counterFrame(_ proxy:GeometryProxy,blocked:[CGRect]) -> CGRect? {
        guard let diagnostic, shelf.panel==nil, shelf.foreground, !shelf.hidden,
              shelf.renderer.counter, region?.hidden != true, !shelf.loading,
              !shelf.resumePrompt, !shelf.selectFile, shelf.alert == nil, shelf.progress == nil,
              phase == .active else { return nil }
        let s=proxy.safeAreaInsets
        let usable=CGRect(x:s.leading,y:s.top,width:max(0,proxy.size.width-s.leading-s.trailing),
                          height:max(0,proxy.size.height-s.top))
        let extra:[CGRect]
        if let region {
            let origin=proxy[region.bounds].origin
            extra=(region.reserved+region.folded).map { $0.offsetBy(dx:origin.x,dy:origin.y) }
        } else { extra=[] }
        return CounterPlacement.topFrame(in:usable,picture:proxy[diagnostic.bounds],
                                         excluding:blocked+extra,lineHeight:shelf.renderer.hudOptions.size.height)
    }

    private func track(_ region:VolumeRegion,_ proxy:GeometryProxy) -> CGRect? {
        let inset=proxy.safeAreaInsets
        let safe=CGRect(x:inset.leading,y:inset.top,
                        width:max(0,proxy.size.width-inset.leading-inset.trailing),
                        height:max(0,proxy.size.height-inset.top-inset.bottom))
        let clip=region.viewport.map { proxy[$0] } ?? safe
        return VolumeMeterBounds.track(proxy[region.bounds],in:safe.intersection(clip))
    }

    private func placement(_ proxy: GeometryProxy,blocked:[CGRect]=[]) -> VolumeMeterBounds? {
        let safe = proxy.safeAreaInsets
        let bounds = CGRect(x:safe.leading,y:safe.top,
                            width:max(0,proxy.size.width-safe.leading-safe.trailing),
                            height:max(0,proxy.size.height-safe.top-safe.bottom))
        if let region {
            let origin = proxy[region.bounds].origin
            func atWindow(_ r:CGRect) -> CGRect { r.offsetBy(dx:origin.x,dy:origin.y) }
            let picture=atWindow(region.picture)
            let occupied=region.reserved.map(atWindow)+blocked
            // Keep the same off-art slot while the rail opens or closes.
            // Borrow a folded key only if the full rail would cost artwork.
            if !region.folded.isEmpty,
               let stable=VolumeMeterBounds.fit(in:bounds,picture:picture,
                                                 reserved:occupied+region.folded.map(atWindow)),
               !stable.overPicture { return stable }
            return VolumeMeterBounds.fit(in:bounds,picture:picture,reserved:occupied)
        }
        // In editors and modals let the system provide its own feedback.
        guard shelf.panel == nil, shelf.engine != nil else { return nil }
        return VolumeMeterBounds.fit(in:bounds,picture:bounds,reserved:blocked)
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

/// The same measurements can be shown in one line at the top of a scene.
/// The full content is kept for a wide display. Shorter views yield less
/// critical details before they reduce the legibility of the current FPS.
@MainActor
private struct PerformanceStrip: View {
    @ObservedObject var feed:ReaderCounterFeed
    let items:ReaderHUDOptions
    let width:CGFloat

    var body:some View {
        if let sample=feed.caption {
            let lines=sample.lines(items,width:width)
            if let first=lines.first {
                Group {
                    if lines.count==1 {
                        label(first)
                    } else {
                        // Narrow split screens cycle the complete set of chosen
                        // items, leaving the picture, controls and tap area alone.
                        TimelineView(.periodic(from:.now,by:4)) { tick in
                            let i=Int(tick.date.timeIntervalSince1970/4) % lines.count
                            label(lines[i])
                        }
                    }
                }
                #if targetEnvironment(simulator)
                .onAppear { InterfaceDemo.counterObserver?(true) }
                .onDisappear { InterfaceDemo.counterObserver?(false) }
                #endif
            }
        }
    }

    private func label(_ line:String) -> some View {
        Text(verbatim:line)
            .font(.system(size:items.size.points,weight:.medium,design:.monospaced))
            .lineLimit(1)
            .minimumScaleFactor(0.72)
            .foregroundColor(.white)
            .padding(.horizontal,6)
            .frame(maxHeight:.infinity)
            .background(Color.black.opacity(0.72),in:RoundedRectangle(cornerRadius:4))
            .clipped()
    }
}

private struct Meter: View {
    let level: Float
    let ink: VolumeInk
    let slot: VolumeMeterBounds
    let compact: Bool
    private var icon: some View {
        Image(systemName:level <= 0 ? "speaker.slash.fill" :
                (level < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.2.fill"))
            .font(.system(size:12,weight:.medium)).frame(width:16,height:16)
    }
    var body: some View {
        Group {
            if compact {
                HStack(spacing:slot.rect.width<60 ? 2:5) {
                    icon
                    Text("\(MediaOutputLevel.percent(level))%").font(Antique.type(slot.rect.width<60 ? 12:14)).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.82)
                }
            } else if slot.vertical {
                VStack(spacing:7) { track.frame(width:4); icon }.padding(.vertical,8)
            } else {
                HStack(spacing:7) {
                    icon
                    track.frame(height:4)
                    Text(MediaOutputLevel.percent(level)).font(.system(size:12,weight:.medium))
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
