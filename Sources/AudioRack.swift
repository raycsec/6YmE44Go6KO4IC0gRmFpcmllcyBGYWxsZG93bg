import Foundation
import AVFoundation

@MainActor
final class AudioRack {
    struct Playback {
        let language: VoiceLanguage
        let requested: VoiceLanguage
        let semitones: Double
        let duration: TimeInterval
        let usedPitchUnit: Bool
    }

    private var score: AVAudioPlayer?
    private var scoreURL: URL?
    private var sound: AVAudioPlayer?
    private var fallbackVoice: AVAudioPlayer?
    private var processor: VoiceProcessor?
    private var sessionReady = false
    private var currentSpeaker = ""
    private var voiceToken = UUID()
    private var watchdog: Task<Void, Never>?
    private var paused = false
    private var resumeScore = false
    private var resumeSound = false
    private var resumeVoice = false
    private(set) var speaking = false

    private func activate() {
        guard !sessionReady else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.ambient, mode: .default)
            try session.setActive(true)
            sessionReady = true
        } catch {
            sessionReady = false
        }
    }

    func volumes(_ value: Preferences) {
        score?.volume = Float(value.musicVolume)
        sound?.volume = Float(value.effectVolume)
        processor?.volume = Float(value.effectiveVolume(currentSpeaker))
        fallbackVoice?.volume = Float(value.effectiveVolume(currentSpeaker))
    }

    func playScore(_ url: URL?, volume: Double) {
        guard url != scoreURL else {
            score?.volume = Float(volume)
            if !paused && score?.isPlaying == false { score?.play() }
            return
        }
        score?.stop()
        score = nil
        scoreURL = nil
        guard let url else { return }
        activate()
        guard let player = try? AVAudioPlayer(contentsOf: url) else { return }
        player.numberOfLoops = -1
        player.volume = Float(volume)
        if !paused { player.play() }
        else { resumeScore = true }
        score = player
        scoreURL = url
    }

    func pauseMusic(_ value: Bool) {
        if value { score?.pause(); resumeScore = false }
        else if !paused { score?.play() }
        else { resumeScore = true }
    }

    func playEffect(_ url: URL?, volume: Double) {
        guard let url, volume > 0, !paused else { return }
        activate()
        sound?.stop()
        sound = try? AVAudioPlayer(contentsOf: url)
        sound?.volume = Float(volume)
        sound?.play()
    }

    func speak(_ clips: [MediaPaths.VoiceClip], speaker: String, preference: VoiceLanguage,
               settings: Preferences, originalPitch: Bool = false) -> Playback? {
        stopVoice()
        currentSpeaker = speaker
        let gain = settings.effectiveVolume(speaker)
        guard !paused, gain > 0, !clips.isEmpty else { return nil }
        activate()
        let ticket = voiceToken
        for clip in clips {
            // Select the offset *after* language fallback. Never apply Chinese tuning to a Japanese line.
            let shift = originalPitch ? 0 : settings.pitch(for: speaker, language: clip.language)
            if processor == nil { processor = VoiceProcessor() }
            let duration = processor?.play(file: clip.url, semitones: shift, gain: gain) { [weak self] in
                Task { @MainActor in self?.finished(ticket) }
            }
            if let duration {
                speaking = true
                startWatchdog(duration: duration + 1.0, ticket: ticket)
                return Playback(language: clip.language, requested: preference, semitones: shift,
                                duration: duration, usedPitchUnit: true)
            }
            // Some routes reject an audio-engine format change. Keep the spoken line audible, unshifted.
            if let fallback = try? AVAudioPlayer(contentsOf: clip.url) {
                fallback.volume = Float(gain)
                guard fallback.play() else { continue }
                fallbackVoice = fallback
                speaking = true
                startWatchdog(duration: fallback.duration + 0.15, ticket: ticket)
                return Playback(language: clip.language, requested: preference, semitones: 0,
                                duration: fallback.duration, usedPitchUnit: false)
            }
        }
        return nil
    }

    private func startWatchdog(duration: TimeInterval, ticket: UUID) {
        watchdog?.cancel()
        let boundedDuration = duration.clamped(to: 0.1 ... 3600)
        watchdog = Task { @MainActor [weak self] in
            var seconds = boundedDuration
            while seconds > 0 {
                do { try await Task.sleep(nanoseconds: 100_000_000) } catch { return }
                guard let self, self.voiceToken == ticket, self.speaking else { return }
                if !self.paused { seconds -= 0.1 }
            }
            self?.finished(ticket)
        }
    }

    private func finished(_ ticket: UUID) {
        guard ticket == voiceToken else { return }
        speaking = false
        watchdog?.cancel()
        watchdog = nil
        processor?.stop()
        fallbackVoice = nil
    }

    func stopVoice() {
        voiceToken = UUID()
        resumeVoice = false
        speaking = false
        watchdog?.cancel()
        watchdog = nil
        processor?.stop()
        fallbackVoice?.stop()
        fallbackVoice = nil
    }

    func pause() {
        guard !paused else { return }
        paused = true
        sessionReady = false
        resumeScore = score?.isPlaying == true
        resumeSound = sound?.isPlaying == true
        resumeVoice = speaking
        score?.pause()
        sound?.pause()
        processor?.pause()
        fallbackVoice?.pause()
    }

    func resume() {
        guard paused else { return }
        paused = false
        if resumeScore || resumeSound || resumeVoice { activate() }
        if resumeScore { score?.play() }
        if resumeSound { sound?.play() }
        if resumeVoice && speaking {
            fallbackVoice?.play()
            processor?.resume()
        }
        resumeVoice = false
        resumeSound = false
        resumeScore = false
    }

    func stopAll() {
        stopVoice()
        score?.stop()
        score = nil
        scoreURL = nil
        sound?.stop()
        sound = nil
        resumeScore = false
        resumeSound = false
    }
}

/// Speech has its own signal path. Sound effects and background loops never enter the time-pitch unit.
@MainActor
private final class VoiceProcessor {
    private let engine = AVAudioEngine()
    private let source = AVAudioPlayerNode()
    private let tuner = AVAudioUnitTimePitch()
    private var configuredFormat: AVAudioFormat?
    private var currentFile: AVAudioFile?
    var volume: Float {
        get { source.volume }
        set { source.volume = newValue }
    }

    init() {
        engine.attach(source)
        engine.attach(tuner)
    }

    func play(file url: URL, semitones: Double, gain: Double,
              ended: @escaping @Sendable () -> Void) -> TimeInterval? {
        do {
            let file = try AVAudioFile(forReading: url)
            let format = file.processingFormat
            guard (1 ... 2).contains(Int(format.channelCount)), format.sampleRate > 0, file.length > 0,
                  engine.outputNode.outputFormat(forBus: 0).channelCount > 0 else { return nil }
            if configuredFormat?.channelCount != format.channelCount ||
                configuredFormat?.sampleRate != format.sampleRate {
                engine.stop()
                if configuredFormat != nil {
                    engine.disconnectNodeOutput(source)
                    engine.disconnectNodeOutput(tuner)
                }
                engine.connect(source, to: tuner, format: format)
                engine.connect(tuner, to: engine.mainMixerNode, format: format)
                configuredFormat = format
            }
            tuner.rate = 1
            tuner.pitch = Float(semitones * 100)
            tuner.bypass = abs(semitones) < 0.01
            source.volume = Float(gain)
            engine.prepare()
            if !engine.isRunning { try engine.start() }
            currentFile = file
            source.scheduleFile(file, at: nil, completionCallbackType: .dataPlayedBack) { _ in ended() }
            source.play()
            return Double(file.length) / format.sampleRate
        } catch {
            stop()
            return nil
        }
    }

    func stop() {
        guard currentFile != nil else { return }
        source.stop()
        engine.pause()
        currentFile = nil
    }

    func pause() {
        guard currentFile != nil else { return }
        source.pause()
        engine.pause()
    }

    func resume() {
        guard currentFile != nil else { return }
        do {
            try engine.start()
            source.play()
        } catch {
            stop()
        }
    }
}
