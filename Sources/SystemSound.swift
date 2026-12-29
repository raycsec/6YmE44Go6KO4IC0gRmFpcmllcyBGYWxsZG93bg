import SwiftUI
import AVFoundation
import MediaPlayer
import Combine

/// One read-only meter for the current output route. A KVO callback can be
/// queued behind a device change. Sample the active session on the main
/// queue instead of applying the old route's value to the new one.
@MainActor
final class MediaOutputLevel: ObservableObject {
    static let shared = MediaOutputLevel()
    @Published private(set) var level: Float?
    private var observation: AnyCancellable?

    private init() {
        let session = AVAudioSession.sharedInstance()
        let center = NotificationCenter.default
        // Delivery may originate off the main actor. Strip the notification
        // payload before the queue hop, without touching application state.
        let volume = session.publisher(for:\.outputVolume).map { @Sendable _ in () }
        let route = center.publisher(for: AVAudioSession.routeChangeNotification).map { @Sendable _ in () }
        let reset = center.publisher(for: AVAudioSession.mediaServicesWereResetNotification).map { @Sendable _ in () }
        observation = Publishers.Merge3(volume, route, reset)
            .receive(on:DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }
        refresh()
    }

    func refresh() {
        let raw = AVAudioSession.sharedInstance().outputVolume
        guard raw.isFinite else { return }
        let next = min(1,max(0,raw))
        if level != next { level = next }
    }

    /// Display the mute boundary exactly, including very quiet Bluetooth
    /// routes whose first positive step is below half a percent.
    nonisolated static func percent(_ value:Float) -> String {
        guard value.isFinite else { return "" }
        if value <= 0 { return "0" }
        return String(max(1,Int((min(1,value)*100).rounded())))
    }
}

/// Settings hosts the real system control. The mixer still applies only the
/// game's relative gains. Output volume is never written through KVC or a
/// private subview, and connecting a fixed-volume route is left to iOS.
@MainActor
private struct VolumeTrack: UIViewRepresentable {
    let ink: VolumeInk
    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView(frame: .zero)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.accessibilityIdentifier = "system-volume-slider"
        style(view,accent:UIColor(ink.tint))
        return view
    }

    func updateUIView(_ view: MPVolumeView, context: Context) {
        let accent = UIColor(ink.tint)
        guard view.tintColor != accent else { return }
        style(view,accent:accent)
    }

    private func style(_ view: MPVolumeView, accent: UIColor) {
        view.tintColor = accent
        for (state, symbol) in [(UIControl.State.normal,"diamond.fill"),
                                (UIControl.State.highlighted,"diamond.inset.filled")] {
            let config = UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
            let thumb = UIImage(systemName: symbol, withConfiguration: config)?
                .withTintColor(accent, renderingMode: .alwaysOriginal)
            view.setVolumeThumbImage(thumb, for: state)
        }
    }
}

/// Same typography and bevel as the local theme. The compact readout and
/// full-size track share tints but have very different interaction rules.
struct VolumeInk {
    let plate: Color
    let tint: Color
    init(_ theme: ThemeSpec?) {
        switch theme?.mediaPalette ?? (theme?.thirdInterface == true ? .brass : .silver) {
        case .rose:
            plate = Color(red:0.19,green:0.10,blue:0.18)
            tint = Color(red:1,green:0.84,blue:0.74)
        case .sea:
            plate = Color(red:0.05,green:0.16,blue:0.20)
            tint = Color(red:0.77,green:0.94,blue:0.94)
        case .brass:
            plate = Antique.night
            tint = Antique.gilt
        default:
            plate = Antique.deep
            tint = Antique.highlight
        }
    }
}

@MainActor
struct SystemSoundControl: View {
    private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
    @EnvironmentObject private var shelf: Shelf
    @ObservedObject private var output = MediaOutputLevel.shared
    private var ink: VolumeInk { VolumeInk(shelf.index?.story.theme) }

    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            HStack(spacing:6) {
                Image(systemName: output.level == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .accessibilityHidden(true)
                Text(uiLanguage.ui("系统音量")).font(Antique.type(15))
                Spacer(minLength:0)
                if let level=output.level {
                    Text("\(MediaOutputLevel.percent(level))%").monospacedDigit()
                }
            }
            .foregroundColor(ink.tint).padding(.top,7)
            .accessibilityElement(children:.combine)
            .accessibilityIdentifier("system-volume-level")
            .accessibilityLabel(Text(uiLanguage.ui("系统音量")))
            .accessibilityValue(Text(verbatim:output.level.map { MediaOutputLevel.percent($0) + "%" } ?? ""))
            VolumeTrack(ink:ink)
                .frame(maxWidth:.infinity,minHeight:44)
            Text(output.level == 0 ? uiLanguage.ui("系统音量为零。请用音量键或上方滑块调高音量。") :
                uiLanguage.ui("与音量键同步。若无声，请检查静音模式和当前输出设备。"))
                .font(.footnote).foregroundColor(Antique.ivory)
                .fixedSize(horizontal:false,vertical:true).padding(.bottom,8)
        }
        .padding(.horizontal,10).background(ink.plate)
        .modifier(Beveled(metallic:true,inset:true))
        .onAppear { output.refresh() }
    }
}

@MainActor
struct ModelTrialControl: View {
    private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
    @EnvironmentObject private var shelf: Shelf
    let skin: ClassicSkin?
    let current: () -> Bool
    private var trial: VoiceTrialState { shelf.voiceTrial }
    private var waiting: Bool { shelf.trialRecovery != nil }
    private var canCancel: Bool { waiting || trial.running }

    private var button: some View {
        let cancel=canCancel, press=shelf.trialPress
        return Button {
            guard current(), cancel == canCancel, shelf.claimTrialPress(press) else { return }
            if cancel { shelf.cancelVoiceTrial() } else { shelf.startVoiceTrial() }
        } label: {
            Label(canCancel ? uiLanguage.ui("取消试听") : uiLanguage.ui("本机生成试听"),systemImage:canCancel ? "stop.fill" : "waveform")
                .frame(maxWidth:.infinity,minHeight:44)
        }
        .accessibilityIdentifier("live-voice-trial")
    }

    var body: some View {
        VStack(alignment:.leading,spacing:6) {
            Text(uiLanguage.ui("Core ML · 中文旁白")).font(Antique.type(16)).foregroundColor(Antique.gilt)
            Text(VoiceTrialState.text).font(.callout)
            if let skin { button.buttonStyle(FileButtonStyle(skin:skin,selected:canCancel)) }
            else { button.buttonStyle(.borderedProminent) }
            Text(waiting ? uiLanguage.ui("正在恢复音频输出") : uiLanguage.notice(trial.message)).font(.footnote).accessibilityIdentifier("live-voice-state")
            if !waiting, let summary=trial.timingText(in:uiLanguage,info:shelf.trialTiming,
                                                       streamed:shelf.trialStreamed) {
                Text(summary).monospacedDigit().font(.footnote)
                    .lineLimit(nil).fixedSize(horizontal:false,vertical:true)
                    .frame(maxWidth:.infinity,alignment:.leading)
                    .accessibilityIdentifier("live-voice-timing")
            }
            if shelf.systemOutputMuted {
                Text(uiLanguage.ui("系统音量为零")).foregroundColor(Antique.gilt).font(.footnote)
            }
        }
        .fixedSize(horizontal:false,vertical:true).foregroundColor(Antique.ivory)
        .padding(9).background(Antique.night).modifier(Beveled(metallic:true,inset:true))
    }

}

private extension VoiceTrialState {
    /// Streaming can begin before the complete render has any timing data.
    func timingText(in language:SubtitleLanguage, info:VoiceTrialTiming?, streamed:Bool) -> String? {
        let first=firstSoundMilliseconds.flatMap { $0.isFinite && $0>=0 ? $0:nil }
        let render=inferenceMilliseconds.flatMap { $0.isFinite && $0>0 ? $0:nil }
        guard first != nil || render != nil else { return nil }
        return language.paired { lang in
            func seconds(_ ms:Double) -> String { String(format:"%.2f 秒",ms/1000) }
            // Keep the side of the one-second / real-time boundary after rounding.
            func nearOne(_ value: Double) -> String {
                let number = String(format:"%.2f",value)
                guard value != 1, number == String(format:"%.2f",1.0) else { return number }
                return (value < 1 ? "<" : ">") + number
            }
            var items=[String]()
            if let first { items.append(lang.ui("首音 ","最初の音まで ")+nearOne(first/1000)+" 秒") }
            if let render {
                items.append(lang.ui("合成 ")+seconds(render))
                if let info,info.inferenceMilliseconds==render {
                    let ratio=info.renderRTF<0.01 ? "<0.01" : nearOne(info.renderRTF)
                    items.append("RTF "+ratio)
                    if case .completed=self {
                        items.append("PCM "+String(format:"%.3f 秒",Double(info.sampleCount)/24_000))
                    }
                    items.append(info.modelReused ? lang.ui("模型复用","モデル再利用") :
                        lang.ui("模型载入 ","モデル読込 ")+seconds(info.modelOpenSeconds*1000))
                }
            }
            if streamed { items.append(lang.ui("流式","ストリーミング")) }
            else if case .completed=self { items.append("AAC") }
            return items.joined(separator:"  ·  ")
        }
    }
}
