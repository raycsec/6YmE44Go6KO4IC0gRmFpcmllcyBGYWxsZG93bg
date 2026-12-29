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

/// Completed trials from this view only. Use original PCM lengths, not the rounded labels.
private struct WarmTrialSeries {
    private var armed = false
    private(set) var count = 0
    private var milliseconds = 0.0
    private var samples = 0.0

    mutating func begin() {
        if armed { self = Self() }
        armed = true
    }

    mutating func receive(_ state: VoiceTrialState, timing: VoiceTrialTiming?, streamed: Bool) {
        guard !state.running else { return }
        guard case .completed(let duration, _) = state else { self = Self(); return }
        guard armed else { return }
        guard streamed, let timing, timing.modelReused,
              timing.inferenceMilliseconds == duration else { self = Self(); return }
        armed = false
        count += 1
        milliseconds += duration
        samples += Double(timing.sampleCount)
    }

    var ratio: Double? { count >= 2 && !armed ? milliseconds * 24 / samples : nil }

    func summary(_ language: SubtitleLanguage) -> String? {
        guard let value = ratio else { return nil }
        var number = String(format:"%.2f", value)
        if value < 0.01 { number = "<0.01" }
        else if value != 1, number == String(format:"%.2f", 1.0) {
            number = (value < 1 ? "<" : ">") + number
        }
        return language.ui("模型复用 · \(count) 次流式合成综合 RTF \(number)",
                           "モデル再利用・ストリーミング \(count) 回の総合 RTF \(number)")
    }
}

/// The window counts file-data lookups. The trial bypasses it unconditionally.
private enum TrialGuide {
    static func text(_ language: SubtitleLanguage, memoryHit: Int?) -> String {
        language.paired { lang in
            let lookup: String
            if let percent = memoryHit, (0...100).contains(percent) {
                lookup = lang.ui("本次阅读的语音文件内存缓存命中率 \(percent)%。",
                                 "今回の音声ファイルのメモリキャッシュ命中率は \(percent)％ です。")
            } else {
                lookup = lang.ui("本次阅读还没有查询语音文件缓存。",
                                 "今回はまだ音声ファイルのキャッシュを参照していません。")
            }
            return [
                lookup + lang.ui("试听每次都用本机 0.6B 模型重新生成。",
                                 "試聴するたびに端末の 0.6B モデルで新しく生成します。"),
                lang.ui("重开应用后先试听一次，再留在本页连续测。模型复用表示模型仍在内存中。",
                        "アプリを再起動して一度試聴し、この画面で続けて測ります。モデル再利用はメモリ上のモデルを使ったことを示します。"),
                lang.ui("首音从提交请求算起。流式检测混音输出，AAC 检测播放器电平。扬声器和蓝牙的额外延迟未计入。",
                        "要求時から最初の音までを、ストリーミングではミキサー出力、AAC では再生レベルで測ります。スピーカーや Bluetooth の追加遅延は含みません。"),
                lang.ui("RTF 是合成时间除以 PCM 时长，不含排队和模型载入。小于 1 表示合成快于原始音频时长。",
                        "RTF は合成時間を PCM の長さで割った値です。待ち時間とモデル読込は除きます。1 未満なら音声の長さより短い時間で合成できています。"),
                lang.ui("连续完成至少两次模型复用的流式试听后，按合成总时间和 PCM 总时长计算综合 RTF。",
                        "モデルを再利用したストリーミング試聴を連続で 2 回以上終えると、合成時間と PCM の長さの合計から総合 RTF を計算します。")
            ].joined(separator:"\n\n")
        }
    }
}

@MainActor
struct ModelTrialControl: View {
    @State private var showingGuide = false
    @Environment(\.scenePhase) private var phase
    @State private var series = WarmTrialSeries()
    private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
    @EnvironmentObject private var shelf: Shelf
    let skin: ClassicSkin?
    let current: () -> Bool
    private var trial: VoiceTrialState { shelf.voiceTrial }
    private var waiting: Bool { shelf.trialRecovery != nil }
    private var canCancel: Bool { waiting || trial.running }

    private var guidance: some View {
        let visible = showingGuide
        return VStack(alignment:.leading,spacing:4) {
            Button {
                guard current(), phase == .active, showingGuide == visible else { return }
                showingGuide.toggle()
            } label: {
                HStack(spacing:6) {
                    Image(systemName:visible ? "chevron.up" : "chevron.down")
                        .accessibilityHidden(true)
                    Text(visible ? uiLanguage.ui("收起试听说明","試聴の説明を閉じる")
                                 : uiLanguage.ui("首音、RTF 与缓存","最初の音・RTF・キャッシュ"))
                        .fixedSize(horizontal:false,vertical:true)
                }
                .foregroundColor(Antique.gilt)
                .frame(maxWidth:.infinity,minHeight:44,alignment:.leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("live-voice-guide")
            if visible {
                Text(TrialGuide.text(uiLanguage,memoryHit:shelf.speechWindow.hitPercent))
                    .monospacedDigit().fixedSize(horizontal:false,vertical:true)
                    .frame(maxWidth:.infinity,alignment:.leading)
                    .accessibilityIdentifier("live-voice-guide-text")
                if !waiting, case .completed(let ms,let first)=trial,
                   let info=shelf.trialTiming, info.inferenceMilliseconds==ms, let row=info.readout {
                    Text(uiLanguage.ui("长按下方数据可复制。packet 为首个非空 PCM 块送出，cursor 为首次观察到播放进度，sound 为检测到音频信号。单位毫秒。power 只记提交与结束。短横线表示未测得或不适用。",
                                       "下の数値を長押しでコピー。packet は最初の空でない PCM の送出、cursor は最初の再生進行の観測、sound は最初の音声信号の検出です。単位はミリ秒。power は要求時と終了時のみ。ハイフンは未検出または対象外です。"))
                        .fixedSize(horizontal:false,vertical:true)
                    Text(verbatim:row.line(info,first:first,stream:shelf.trialStreamed,
                                           warm:series.count,ratio:series.ratio))
                        .font(.caption.monospacedDigit()).textSelection(.enabled)
                        .fixedSize(horizontal:false,vertical:true)
                        .accessibilityIdentifier("live-voice-feedback")
                }
            }
        }
        .font(.footnote)
    }

    private var button: some View {
        let cancel=canCancel, press=shelf.trialPress
        return Button {
            guard current(), cancel == canCancel, shelf.claimTrialPress(press) else { return }
            if cancel { shelf.cancelVoiceTrial() } else { series.begin(); shelf.startVoiceTrial() }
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
                if case .completed = trial, let row = series.summary(uiLanguage) {
                    Text(row).monospacedDigit().font(.footnote)
                        .fixedSize(horizontal:false,vertical:true)
                        .accessibilityIdentifier("live-voice-series")
                }
            }
            if shelf.systemOutputMuted {
                Text(uiLanguage.ui("系统音量为零")).foregroundColor(Antique.gilt).font(.footnote)
            }
            guidance
        }
        .fixedSize(horizontal:false,vertical:true).foregroundColor(Antique.ivory)
        .padding(9).background(Antique.night).modifier(Beveled(metallic:true,inset:true))
        .onChange(of: trial) { state in
            series.receive(state, timing:shelf.trialTiming, streamed:shelf.trialStreamed)
        }
        .onChange(of: phase) { state in if state != .active { series = WarmTrialSeries() } }
        .onChange(of: waiting) { recovering in if recovering { series = WarmTrialSeries() } }
        .onDisappear { series = WarmTrialSeries(); showingGuide = false }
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
            else if case .completed = self { items.append(lang.ui("首音未测得","音声開始を検出できませんでした")) }
            if let render {
                items.append(lang.ui("合成 ")+seconds(render))
                if let info,info.inferenceMilliseconds==render {
                    let ratio=info.renderRTF<0.01 ? "<0.01" : nearOne(info.renderRTF)
                    items.append(lang.ui("本句 RTF ","今回の RTF ")+ratio)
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
