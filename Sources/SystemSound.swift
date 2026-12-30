import SwiftUI
import UIKit
import AVFoundation
import MediaPlayer
import Combine
#if canImport(CoreML) && canImport(Accelerate)
import CoreML
#endif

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

/// Memory lookups are per reading session. Trials bypass the file cache.
private enum TrialDiagnostics {
    typealias Cache = (requests:Int,hits:Int,clips:Int,bytes:Int)

    static func cache(_ value:Cache, _ lang:SubtitleLanguage) -> String {
        lang.paired { l in
            let hit = value.requests == 0 ? l.ui("尚无查询","参照なし") :
                "\(value.hits)/\(value.requests) · \(Int((Double(value.hits)*100/Double(value.requests)).rounded()))%"
            let size=String(format:"%.2f MiB",Double(value.bytes)/1_048_576)
            return l.ui("语音内存缓存 · 命中 \(hit)\n\(value.clips) 条 · \(size)",
                        "音声メモリキャッシュ・ヒット \(hit)\n\(value.clips) 件・\(size)")
        }
    }

    // A generated PCM block may have been offered before the mixer chose AAC.
    // Keep V04 packetMS exclusive to a committed stream.
    private static func fallbackOffer(_ row:TrialReadout, stream:Bool) -> Double? {
        guard !stream, let ms=row.packetMS, ms.isFinite, ms>=0 else { return nil }
        return ms
    }

    static func metrics(_ row:TrialReadout, stream:Bool, _ lang:SubtitleLanguage) -> String {
        lang.paired { l in
            func thermal(_ token:String) -> String {
                let state:String
                switch token.split(separator:"+").first {
                case "nominal": state=l.ui("正常","正常")
                case "fair": state=l.ui("稍热","やや高い")
                case "serious": state=l.ui("高温","高温")
                case "critical": state=l.ui("过热","過熱")
                default: state="—"
                }
                return token.hasSuffix("+lowPower") ? state+l.ui(" · 省电","・省電力") : state
            }
            func ms(_ x:Double?) -> String {
                guard let x,x.isFinite,x>=0 else { return "—" }
                return String(format:"%.1f ms",x)
            }
            var items=[String]()
            if let delay=row.queueMS {
                items.append(l.ui("生成队列等待 ","生成キューの待機 ")+ms(delay))
            }
            if let frame=row.renderToCodecMS {
                items.append(l.ui("合成开始至首个编码帧 ","合成開始から最初のコーデックフレーム ")+ms(frame))
            }
            if let packet=row.renderToPacketMS {
                items.append(l.ui("合成开始至首包 ","合成開始から最初の PCM ")+ms(packet))
            }
            if stream { items.append(l.ui("点按至首包 ","タップから最初の PCM ")+ms(row.packetMS)) }
            else if let offered=fallbackOffer(row, stream:stream) {
                items.append(l.ui("点按至首包 ","タップから最初の PCM ")+ms(offered)+l.ui(" · 改用 AAC 播放","・AAC で再生"))
            }
            items.append(l.ui("首次播放进度 ","初回の再生進行 ")+ms(row.cursorMS))
            if stream { items.append(l.ui("等待或暂停 \(row.waitingEvents) 次","待機・中断 \(row.waitingEvents) 回")) }
            if stream,let n=row.refills {
                items.append(l.ui("队列耗尽后续接 \(n) 次","キュー枯渇後の再開 \(n) 回"))
            }
            items.append(l.ui("热状态 ","熱状態 ")+thermal(row.before)+" → "+thermal(row.after))
            return items.joined(separator:"\n")
        }
    }

    // The neutral trial is Mandarin even when the interface is in Japanese.
    // Configuration applies only to talker + upMall. No hardware residency claim.
    private static var context: String {
        let units:String
        #if canImport(CoreML) && canImport(Accelerate)
        switch VoiceCompute.units {
        case .cpuAndNeuralEngine: units="cpuAndNeuralEngine"
        case .cpuOnly: units="cpuOnly"
        default: units="other"
        }
        #else
        units="unknown"
        #endif
        return " lang=zh config=\(units)"
    }

    // A separate status record never includes a previous take's audio metrics.
    static func terminal(_ state:VoiceTrialState) -> String? {
        let code:String
        switch state {
        case .cancelled: code="cancelled"
        case .failed(let cause):
            switch cause {
            case .disabled: code="disabled"
            case .unsupported: code="unsupported"
            case .absent: code="absent"
            case .reference: code="reference"
            case .damaged: code="damaged"
            case .storage: code="storage"
            case .memory: code="memory"
            case .constrained: code="constrained"
            case .inference: code="inference"
            case .invalid: code="invalid"
            case .encoding: code="encoding"
            case .muted: code="muted"
            case .playback: code="playback"
            case .timeout: code="timeout"
            case .cancelled: code="cancelled"
            }
        default: return nil
        }
        return "V04S \(TrialReadout.environment) outcome=\(code)" + context
    }

    static func payload(_ info:VoiceTrialTiming, trial:VoiceTrialState, stream:Bool,
                        warm:Int, ratio:Double?, cache:Cache) -> String? {
        guard case .completed(let ms,let first)=trial,info.inferenceMilliseconds==ms,
              let row=info.readout else { return nil }
        let offer=fallbackOffer(row, stream:stream).map { " offerMS=\($0)" } ?? ""
        let refill = stream ? row.refills.map { " refills=\($0)" } ?? "" : ""
        return row.line(info,first:first,stream:stream,warm:warm,ratio:ratio)
            + " cacheHits=\(cache.hits) cacheLookups=\(cache.requests)"
            + " cacheFiles=\(cache.clips) cacheBytes=\(cache.bytes)" + offer + context + refill
    }
}

@MainActor
struct ModelTrialControl: View {
    @State private var guide: UUID?
    @State private var copied: UInt64?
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
        let open=guide
        return VStack(alignment:.leading,spacing:5) {
            Button {
                guard current(), phase == .active, guide==open else { return }
                guide = open == nil ? UUID() : nil
                copied=nil
            } label: {
                HStack(spacing:6) {
                    Image(systemName:open != nil ? "chevron.up" : "chevron.down").accessibilityHidden(true)
                    Text(open == nil ? uiLanguage.ui("调试诊断","デバッグ診断") :
                                       uiLanguage.ui("收起调试诊断","診断を閉じる"))
                        .fixedSize(horizontal:false,vertical:true)
                }
                .foregroundColor(Antique.gilt)
                .frame(maxWidth:.infinity,minHeight:44,alignment:.leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("live-voice-guide")
            if let open { diagnosticRows(open) }
        }
        .font(.footnote).lineLimit(nil)
    }

    @ViewBuilder private func diagnosticRows(_ open:UUID) -> some View {
        let cache=shelf.speechWindow.trialCacheSnapshot
        Text(TrialDiagnostics.cache(cache,uiLanguage))
            .accessibilityIdentifier("live-voice-guide-text")
            .fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
        if !waiting,let summary=trial.timingText(in:uiLanguage,info:shelf.trialTiming,
                                                 streamed:shelf.trialStreamed) {
            Text(summary).monospacedDigit().fixedSize(horizontal:false,vertical:true)
                .accessibilityIdentifier("live-voice-timing")
            if case .completed=trial,let combined=series.summary(uiLanguage) {
                Text(combined).monospacedDigit().fixedSize(horizontal:false,vertical:true)
                    .accessibilityIdentifier("live-voice-series")
            }
            if let info=shelf.trialTiming,let row=info.readout,
               let data=TrialDiagnostics.payload(info,trial:trial,stream:shelf.trialStreamed,
                                                 warm:series.count,ratio:series.ratio,cache:cache) {
                Text(TrialDiagnostics.metrics(row,stream:shelf.trialStreamed,uiLanguage))
                    .monospacedDigit().fixedSize(horizontal:false,vertical:true)
                    .textSelection(.enabled)
                copyReport(data,open:open,info:info)
            }
        } else if !waiting,let status=TrialDiagnostics.terminal(trial) {
            copyReport(status,open:open,info:nil)
        }
    }

    private func copyReport(_ data:String,open:UUID,info:VoiceTrialTiming?) -> some View {
        let press=shelf.trialPress, state=trial, trace=shelf.trialTrace
        let title=info == nil ? uiLanguage.ui("复制本次试听状态","今回の試聴状態をコピー")
                              : uiLanguage.ui("复制诊断数据","診断データをコピー")
        return Button {
            guard current(),phase == .active,guide==open,!waiting,
                  shelf.trialPress==press,trial==state,shelf.trialTrace === trace else { return }
            if let info {
                guard shelf.trialTiming==info,case .completed=trial else {return}
            } else {
                guard TrialDiagnostics.terminal(trial)==data else {return}
            }
            let report = info == nil ? data + trace.fields(for:trial) : data
            UIPasteboard.general.setItems([["public.utf8-plain-text":report]],
                options:[.localOnly:true,.expirationDate:Date().addingTimeInterval(300)])
            copied=press
        } label: {
            Text(copied == press ? uiLanguage.ui("已复制 · 5 分钟","コピー済み・5 分間") : title)
                .fixedSize(horizontal:false,vertical:true)
                .frame(maxWidth:.infinity,minHeight:44,alignment:.leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundColor(Antique.gilt)
        .accessibilityIdentifier(info == nil ? "live-voice-status" : "live-voice-feedback")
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
        .onDisappear { series = WarmTrialSeries(); guide=nil; copied=nil }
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
            if let first { items.append(lang.ui("首次检测到声音 ","最初の音声検出 ")+nearOne(first/1000)+" 秒") }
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
