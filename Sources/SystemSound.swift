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

    static func memory(_ row:VoiceMemory.Reading,trial:Bool,_ lang:SubtitleLanguage) -> String {
        func size(_ value:Int?) -> String {
            guard let value else { return "—" }
            return String(format:"%.1f MiB",Double(value)/Double(VoiceMemory.mib))
        }
        return lang.paired { l in
            let stage:String
            switch row.stage {
            case .admission: stage=l.ui("启动检查","起動判定")
            case .verification: stage=l.ui("模型核验","モデル検証")
            case .encoder: stage=l.ui("音色编码器","話者エンコーダー")
            case .reference: stage=l.ui("参考音分析","参照音声の解析")
            case .host: stage=l.ui("词表加载","語彙の読み込み")
            case .vocoder: stage=l.ui("声码器","ボコーダー")
            case .decode: stage=l.ui("逐帧解码","フレーム復号")
            case .prefill: stage=l.ui("预填充","プリフィル")
            case .predictor: stage=l.ui("码本预测","コード予測")
            case .state: stage=l.ui("上下文缓存","コンテキストキャッシュ")
            case .synthesis: stage=l.ui("语音合成","音声合成")
            case .recovery: stage=l.ui("预测恢复","予測の復旧")
            case .audio: stage=l.ui("音频准备","音声準備")
            }
            let title=trial ? l.ui("本次试听","今回の試聴") : l.ui("最近剧情合成","直近の台詞合成")
            var lines=[title+" · "+stage]
            switch row.reason {
            case .budget:
                lines.append(l.ui("进程余量低于门槛。请稍后重试，若反复出现，请检查签名是否支持扩展内存。",
                                  "この段階のメモリが不足しています。再試行し、繰り返す場合は署名のメモリ上限拡張を確認してください。"))
            case .warning:
                lines.append(l.ui("收到系统内存警告，回收后请稍等几秒再试。","システムからメモリ警告を受信。数秒待って再試行してください。"))
            case .cooldown: lines.append(l.ui("内存保护期，稍后可手动重试","メモリ保護中です。少し待って再試行してください"))
            case .fft: lines.append(l.ui("未能分配频谱分析缓冲区，请稍后重试。","周波数解析用バッファを確保できません。後でもう一度お試しください。"))
            case nil: break
            }
            lines.append(l.ui("当时可用 ","利用可能 ")+size(row.available)
                         + l.ui(" · 门槛 ","・必要 ")+size(row.required>0 ? row.required:nil))
            lines.append(l.ui("进程占用 ","プロセス使用量 ")+size(row.footprint)
                         + l.ui(" · 采样峰值 ","・観測ピーク ")+size(row.peak))
            lines.append(l.ui("最低余量 ","最小空き ")+size(row.lowest))
            if let estimate=row.estimate,row.tolerance>0 {
                lines.append(l.ui("原估算 ","見積もり ")+size(estimate)+l.ui(" · 容差上限 ","・許容差の上限 ")+size(row.tolerance))
            }
            if row.conserve { lines.append(l.ui("优先节省内存","省メモリを優先")) }
            if let before=row.beforeVerification {
                lines.append(l.ui("核验前后进程占用 ","検証前後のプロセス使用量 ")+size(before)+" → "+size(row.afterVerification))
            }
            if row.staged { lines.append(l.ui("低占用预填充","省メモリのプリフィル")) }
            if row.mapped { lines.append(l.ui("预测权重按需映射","予測の重みをオンデマンドでマップ")) }
            return lines.joined(separator:"\n")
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

/// A small subscriber avoids invalidating the surrounding voice settings on
/// each verification tick. Bytes and completed components have separate scales.
@MainActor
private struct ModelLoadIndicator: View {
    @ObservedObject var meter: VoiceModelMeter
    let language: SubtitleLanguage

    var body: some View {
        if let step = meter.step {
            switch step {
            case .verifying(let percent):
                line(language.ui("核验模型文件","モデルファイルの検証"), "\(percent)%",
                     value: Double(percent), total: 100)
            case .opening(let index):
                let labels = [
                    language.ui("准备参考音色","参照音声の準備"),
                    language.ui("载入词表","語彙の読み込み"),
                    language.ui("载入声码器","ボコーダーの読み込み"),
                    language.ui("载入语音解码器","音声デコーダーの読み込み")
                ]
                let part = min(labels.count, max(1,index))
                line(labels[part-1], "\(part) / \(labels.count)",
                     value: Double(part-1), total: Double(labels.count))
            }
        }
    }

    private func line(_ title:String, _ text:String, value:Double, total:Double) -> some View {
        VStack(alignment:.leading,spacing:4) {
            HStack(spacing:8) {
                Text(verbatim:title).lineLimit(2).minimumScaleFactor(0.8)
                Spacer(minLength:0)
                Text(verbatim:text).monospacedDigit().fixedSize()
            }
            .font(.footnote)
            ProgressView(value:value,total:total)
                .progressViewStyle(.linear)
                .tint(Antique.gilt)
        }
        .accessibilityElement(children:.ignore)
        .accessibilityIdentifier("coreml-loading")
        .accessibilityLabel(Text(verbatim:title))
        .accessibilityValue(Text(verbatim:text))
    }
}

@MainActor
struct ModelTrialControl: View {
    @State private var guide: UUID?
    @State private var copied: UInt64?
    @State private var copiedMemory: UInt64?
    @Environment(\.scenePhase) private var phase
    @State private var series = WarmTrialSeries()
    private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
    @EnvironmentObject private var shelf: Shelf
    let skin: ClassicSkin?
    let current: () -> Bool
    private var trial: VoiceTrialState { shelf.voiceTrial }
    private var waiting: Bool { shelf.trialRecovery != nil }
    private var canCancel: Bool { waiting || trial.running }
    private var trialStatus:String {
        if waiting { return uiLanguage.ui("正在恢复音频输出") }
        if !trial.running, shelf.trialTrace.memory.reading?.reason != nil {
            return uiLanguage.ui("本次试听受内存保护限制","メモリ保護のため試聴を制限しました")
        }
        return uiLanguage.notice(trial.message)
    }

    private var guidance: some View {
        let open=guide
        return VStack(alignment:.leading,spacing:5) {
            Button {
                guard current(), phase == .active, guide==open else { return }
                guide = open == nil ? UUID() : nil
                copied=nil
                copiedMemory=nil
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
            .readerInteractiveStyle(.plain)
            .accessibilityIdentifier("live-voice-guide")
            if let open { diagnosticRows(open) }
        }
        .font(.footnote).lineLimit(nil)
    }

    private func memoryText(_ sample:VoiceMemory.Reading,trial:Bool) -> some View {
        Text(TrialDiagnostics.memory(sample,trial:trial,uiLanguage))
            .font(.footnote).monospacedDigit().fixedSize(horizontal:false,vertical:true)
            .textSelection(.enabled)
            .accessibilityIdentifier(trial ? "live-voice-memory":"story-voice-memory")
    }

    @ViewBuilder private func diagnosticRows(_ open:UUID) -> some View {
        TrialMemoryPreferences(language: uiLanguage, skin: skin) {
            current() && guide == open
        }
        if !waiting,trial.running {
            let trace=shelf.trialTrace
            TimelineView(.periodic(from:.now,by:1)) { _ in
                if let sample=trace.memory.reading { memoryText(sample,trial:true) }
            }
        } else if !waiting,let sample=shelf.trialTrace.memory.reading {
            memoryText(sample,trial:true)
            memoryReport(sample,open:open)
        }
        if let sample=shelf.speechWindow.generationMemory {
            memoryText(sample,trial:false)
        }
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

    // Memory uses an independent schema. Keep the original timing and status
    // reports byte-compatible with desktop importers.
    private func memoryReport(_ row:VoiceMemory.Reading,open:UUID) -> some View {
        let press=shelf.trialPress,trace=shelf.trialTrace
        return Button {
            guard current(),phase == .active,guide==open,!canCancel,
                  shelf.trialPress==press,shelf.trialTrace === trace,trace.memory.reading==row else { return }
            UIPasteboard.general.setItems([["public.utf8-plain-text":row.fields]],
                options:[.localOnly:true,.expirationDate:Date().addingTimeInterval(300)])
            copiedMemory=press
            copied=nil
        } label: {
            Text(copiedMemory == press ? uiLanguage.ui("已复制 · 5 分钟","コピー済み・5 分間")
                                        : uiLanguage.ui("复制内存诊断","メモリ診断をコピー"))
                .fixedSize(horizontal:false,vertical:true)
                .frame(maxWidth:.infinity,minHeight:44,alignment:.leading)
                .contentShape(Rectangle())
        }
        .readerInteractiveStyle(.plain).foregroundColor(Antique.gilt)
        .accessibilityIdentifier("live-voice-memory-copy")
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
            copiedMemory=nil
        } label: {
            Text(copied == press ? uiLanguage.ui("已复制 · 5 分钟","コピー済み・5 分間") : title)
                .fixedSize(horizontal:false,vertical:true)
                .frame(maxWidth:.infinity,minHeight:44,alignment:.leading)
                .contentShape(Rectangle())
        }
        .readerInteractiveStyle(.plain).foregroundColor(Antique.gilt)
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
            ModelLoadIndicator(meter:shelf.modelMeter, language:uiLanguage)
            Text(VoiceTrialState.text).font(.callout)
            if let skin { button.buttonStyle(FileButtonStyle(skin:skin,selected:canCancel)) }
            else { button.readerInteractiveStyle(.borderedProminent) }
            Text(trialStatus).font(.footnote).accessibilityIdentifier("live-voice-state")
            if guide==nil,!canCancel,let sample=shelf.trialTrace.memory.reading,sample.reason != nil {
                memoryText(sample,trial:true)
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

/// These preferences belong to this app installation, not an individual
/// story's settings or save. Existing renders retain their own policy.
@MainActor
private struct TrialMemoryPreferences: View {
    let language: SubtitleLanguage
    let skin: ClassicSkin?
    let current: () -> Bool
    @Environment(\.scenePhase) private var phase
    @AppStorage(VoiceMemory.Policy.relaxedKey, store: .standard) private var relaxed = false
    @AppStorage(VoiceMemory.Policy.extendedKey, store: .standard) private var extended = true

    private enum Declaration { case checking, present, absent, unknown }
    @State private var declaration = Declaration.checking

    private var signatureText: String {
        language.paired { locale in
            let state: String
            switch declaration {
            case .checking: state = locale.ui("检查中", "確認中")
            case .present: state = locale.ui("已声明", "宣言あり")
            case .absent: state = locale.ui("未声明", "宣言なし")
            case .unknown: state = locale.ui("无法确认", "確認できません")
            }
            return locale.ui("签名中的扩展内存权限 · ", "署名内のメモリ上限拡張権限・") + state
        }
    }

    private var nextPolicy: String {
        language.paired { locale in
            let mode = extended ? locale.ui("按系统余量", "システムの空きに合わせる")
                                : locale.ui("节省内存", "メモリ節約")
            let limit = relaxed ? locale.ui("宽松（1 GiB）", "緩和（1 GiB）")
                                : locale.ui("标准", "標準")
            return locale.ui("下次合成 · ", "次回の合成・") + mode + " · " + limit
        }
    }

    @ViewBuilder private var headroom: some View {
        if phase == .active {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let value = VoiceMemory.available.map {
                    String(format: "%.1f MiB", Double($0) / Double(VoiceMemory.mib))
                }
                Text(language.paired { locale in
                    locale.ui("当前进程余量 ", "現在のプロセス空きメモリ ") +
                        (value ?? locale.ui("无法读取", "取得できません"))
                })
                .monospacedDigit().fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityIdentifier("live-voice-headroom")
        }
    }

    @ViewBuilder
    private func option(_ label: String, _ value: Binding<Bool>, id: String) -> some View {
        let enabled = value.wrappedValue
        let checked = Binding(get: { value.wrappedValue }, set: { next in
            guard current(), phase == .active, value.wrappedValue == enabled, next != enabled else { return }
            value.wrappedValue = next
        })
        if let skin {
            let caption = enabled ? language.ui("开", "オン") : language.ui("关", "オフ")
            HStack(spacing: 5) {
                Text(label).font(Antique.type(15)).fixedSize(horizontal: false, vertical: true)
                    .accessibilityHidden(true)
                Spacer(minLength: 0)
                Button(caption) { checked.wrappedValue.toggle() }
                    .buttonStyle(SlateButtonStyle(active: enabled))
                    .frame(width: 65).frame(minHeight: 44)
                    .accessibilityLabel(label).accessibilityValue(caption)
                    .accessibilityAddTraits(enabled ? .isSelected : [])
                    .accessibilityIdentifier(id)
            }
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(BrassBackdrop(skin: skin)).modifier(Beveled(metallic: true))
        } else {
            ReaderFocusSwitch(label, isOn: checked)
                .frame(minHeight: 44)
                .accessibilityIdentifier(id)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            headroom
            Text(signatureText).accessibilityIdentifier("live-voice-signature")
            Text(nextPolicy).foregroundColor(Antique.gilt)
                .accessibilityIdentifier("live-voice-policy")
            Text(language.ui("本应用内所有作品共用，下次试听或合成生效。",
                             "このアプリ内の全作品で共通です。次回の試聴・合成から適用します。"))
            option(language.ui("宽松内存限制", "メモリ制限を緩和"), $relaxed,
                   id: "live-voice-relaxed-memory")
            Text(language.ui("预估缺口不超过 1 GiB（1024 MiB）时仍尝试合成，超过则停止。必要缓冲和系统内存保护仍生效。",
                             "見積もりに対する不足が 1 GiB（1024 MiB）以内なら合成を試み、超えると停止します。必須バッファの確保とシステムのメモリ保護を優先します。"))
            option(language.ui("使用扩展内存", "拡張メモリを使用"), $extended,
                   id: "live-voice-extended-memory")
            Text(language.ui("提高上限需要签名携带扩展内存权限，实际额度由系统决定。关闭后采用节省内存模式。",
                             "上限の拡張には署名に権限が必要です。実際の上限はシステムが決めます。オフにするとメモリを節約します。"))
        }
        .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
        .task {
            let declared = await Task.detached(priority: .utility) {
                SpeechMemorySignature.increased
            }.value
            guard !Task.isCancelled else { return }
            switch declared {
            case true?: declaration = .present
            case false?: declaration = .absent
            case nil: declaration = .unknown
            }
        }
    }
}
