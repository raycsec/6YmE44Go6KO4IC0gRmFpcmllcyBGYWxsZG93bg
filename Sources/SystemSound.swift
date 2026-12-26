import SwiftUI
import AVFoundation
import MediaPlayer
import Combine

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
        return view
    }

    func updateUIView(_ view: MPVolumeView, context: Context) {
        let accent = UIColor(ink.tint)
        guard view.tintColor != accent else { return }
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
    @EnvironmentObject private var shelf: Shelf
    @State private var level: Float = AVAudioSession.sharedInstance().outputVolume
    private var ink: VolumeInk { VolumeInk(shelf.index?.story.theme) }

    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            HStack(spacing:6) {
                Image(systemName: level <= 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .accessibilityHidden(true)
                Text("系统音量").font(Antique.type(15))
                Spacer(minLength:0)
                Text("\(Int((100 * level).rounded()))%").monospacedDigit()
            }
            .foregroundColor(ink.tint).padding(.top,7)
            .accessibilityElement(children:.combine)
            VolumeTrack(ink:ink)
                .frame(maxWidth:.infinity,minHeight:44)
            Text(level <= 0 ? "系统音量为零。请用音量键或上方滑块调高音量。" :
                "与音量键同步。若无声，请检查静音模式和当前输出设备。")
                .font(.footnote).foregroundColor(Antique.ivory)
                .fixedSize(horizontal:false,vertical:true).padding(.bottom,8)
        }
        .padding(.horizontal,10).background(ink.plate)
        .modifier(Beveled(metallic:true,inset:true))
        .onReceive(AVAudioSession.sharedInstance().publisher(for:\.outputVolume)
            .removeDuplicates().receive(on:DispatchQueue.main)) { level = $0 }
    }
}

@MainActor
struct ModelTrialControl: View {
    @EnvironmentObject private var shelf: Shelf
    let skin: ClassicSkin?
    private var trial: VoiceTrialState { shelf.voiceTrial }

    private var button: some View {
        Button {
            if trial.running { shelf.cancelVoiceTrial() } else { shelf.startVoiceTrial() }
        } label: {
            Label(trial.running ? "取消试听" : "本机生成试听",systemImage:trial.running ? "stop.fill" : "waveform")
                .frame(maxWidth:.infinity,minHeight:44)
        }
        .accessibilityIdentifier("live-voice-trial")
    }

    var body: some View {
        VStack(alignment:.leading,spacing:6) {
            Text("Core ML · 中文旁白").font(Antique.type(16)).foregroundColor(Antique.gilt)
            Text(VoiceTrialState.text).font(.callout)
            if let skin { button.buttonStyle(FileButtonStyle(skin:skin,selected:trial.running)) }
            else { button.buttonStyle(.borderedProminent) }
            Text(trial.message).font(.footnote).accessibilityIdentifier("live-voice-state")
            if let ms = trial.inferenceMilliseconds {
                Text("合成 " + seconds(ms) + (trial.firstSoundMilliseconds.map { "  ·  首音 " + seconds($0) } ?? ""))
                    .monospacedDigit().font(.footnote)
                    .accessibilityIdentifier("live-voice-timing")
            }
            if shelf.systemOutputMuted {
                Text("系统音量为零").foregroundColor(Antique.gilt).font(.footnote)
            }
        }
        .fixedSize(horizontal:false,vertical:true).foregroundColor(Antique.ivory)
        .padding(9).background(Antique.night).modifier(Beveled(metallic:true,inset:true))
    }

    private func seconds(_ ms: Double) -> String {
        String(format:"%.2f 秒",ms / 1000)
    }
}
