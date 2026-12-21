import Foundation
@preconcurrency import AVFoundation

/// Main-actor commands only post work. Files, route configuration and the
/// player graph are owned by one serial queue, outside the touch/render loop.
@MainActor
final class AudioRack {
    struct Playback: Sendable {
        let language: VoiceLanguage
        let requested: VoiceLanguage
        let semitones: Double
        let duration: TimeInterval
        let usedPitchUnit: Bool
    }

    private let mixer = AudioMixer()
    private var voice: AudioTicket?
    private var score: AudioTicket?
    private var effect: AudioTicket?
    private var waiter: (UUID, CheckedContinuation<Void,Never>)?
    var speaking: Bool { voice != nil }

    func volumes(_ value: Preferences) {
        mixer.post { $0.volumes(value) }
    }

    func playScore(_ id: String?, paths: MediaPaths?, volume: Double) {
        score?.cancel()
        let next = AudioTicket()
        score = next
        mixer.post { driver in
            guard !next.cancelled else { return }
            let url = paths?.backgroundTrack(id)
            if !next.cancelled { driver.playScore(url, volume: volume) }
        }
    }

    func pauseMusic(_ paused: Bool) { mixer.post { $0.pauseMusic(paused) } }

    func playEffect(_ key: String?, paths: MediaPaths, volume: Double) {
        effect?.cancel()
        if key == "" { mixer.post { $0.stopEffect() }; return }
        guard key?.clean != nil, volume > 0 else { return }
        let next = AudioTicket()
        effect = next
        mixer.post { driver in
            guard !next.cancelled else { return }
            let url = paths.effect(key)
            if !next.cancelled { driver.playEffect(url, volume: volume) }
        }
    }

    func speak(_ key: String?, paths: MediaPaths?, speaker: String, preference: VoiceLanguage,
               settings: Preferences, originalPitch: Bool = false,
               prepared: @escaping @MainActor @Sendable (Playback?) -> Void) {
        stopVoice()
        guard let paths, let key = key?.clean, settings.effectiveVolume(speaker) > 0 else {
            prepared(nil)
            return
        }
        let next = AudioTicket()
        voice = next
        mixer.post { [weak self] driver in
            guard !next.cancelled else { return }
            let candidates = paths.clips(key, preferred:preference)
            guard !next.cancelled else { return }
            let result = driver.speak(candidates, speaker:speaker, preference:preference,
                                      settings:settings, originalPitch:originalPitch, ticket:next) { [weak self] in
                Task { @MainActor [weak self] in self?.finish(next) }
            }
            Task { @MainActor [weak self] in
                guard let self, self.voice === next, !next.cancelled else { return }
                if result == nil { self.finish(next) }
                prepared(result)
            }
        }
    }

    /// Auto-play suspends until the terminal callback. No periodic audio polling.
    func awaitSpeech() async {
        guard speaking, !Task.isCancelled else { return }
        let id = UUID()
        await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                if Task.isCancelled || !speaking { continuation.resume(); return }
                releaseWaiter()
                waiter = (id,continuation)
            }
        }, onCancel: { [weak self] in
            Task { @MainActor [weak self] in
                if self?.waiter?.0 == id { self?.releaseWaiter() }
            }
        })
    }

    private func releaseWaiter() {
        let current = waiter
        waiter = nil
        current?.1.resume()
    }

    private func finish(_ ticket: AudioTicket) {
        guard ticket === voice else { return }
        voice = nil
        releaseWaiter()
    }

    func stopVoice() {
        guard let old = voice else { return }
        old.cancel()
        finish(old)
        mixer.post { $0.stopVoice() }
    }
    func pause() { mixer.post { $0.pause() } }
    func resume() { mixer.post { $0.resume() } }

    func stopAll() {
        stopVoice()
        score?.cancel()
        effect?.cancel()
        mixer.post { $0.stopAll() }
    }
}

/// Tickets can be invalidated while the worker is opening a file.
private final class AudioTicket: @unchecked Sendable {
    private let lock = NSLock()
    private var invalid = false
    var cancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return invalid
    }
    func cancel() {
        lock.lock()
        invalid = true
        lock.unlock()
    }
}

/// All mutable AVFoundation objects are confined to queue. The audio engine
/// callback only enqueues a completion and never waits for the UI.
private final class AudioMixer: @unchecked Sendable {
    private let queue = DispatchQueue(label:"reader.audio", qos:.userInitiated)
    func post(_ body: @escaping @Sendable (AudioMixer) -> Void) {
        queue.async { [self] in body(self) }
    }
    private var onEnd: (@Sendable () -> Void)?
    private var expires: TimeInterval = 0
    private var remaining: TimeInterval = 0
    private var watchdog: DispatchWorkItem?
    private var ticket: AudioTicket?
    private var score: AVAudioPlayer?
    private var scoreURL: URL?
    private var retiring: [UUID:AVAudioPlayer] = [:]
    private func fade(_ old: AVAudioPlayer?, over duration: TimeInterval) {
        guard let old else { return }
        guard duration > 0, old.isPlaying, !paused else { old.stop(); return }
        if retiring.count >= 4 { flushFades() }
        let key = UUID()
        retiring[key] = old
        old.setVolume(0,fadeDuration:duration)
        queue.asyncAfter(deadline:.now()+duration+0.02) { [weak self] in
            self?.retiring.removeValue(forKey:key)?.stop()
        }
    }
    private func flushFades() {
        for clip in retiring.values { clip.stop() }
        retiring.removeAll(keepingCapacity:true)
    }
    private var sound: AVAudioPlayer?
    private var fallbackVoice: AVAudioPlayer?
    private var processor: VoiceProcessor?
    private var sessionReady = false
    private var currentSpeaker = ""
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
        let outgoing = score
        score = nil
        scoreURL = nil
        resumeScore = false
        guard let url else { fade(outgoing,over:0.010);return }
        activate()
        guard let player = try? AVAudioPlayer(contentsOf:url) else {
            fade(outgoing,over:0.010)
            return
        }
        player.numberOfLoops = -1
        player.volume = paused ? Float(volume) : 0
        player.prepareToPlay()
        if !paused {
            player.play()
            player.setVolume(Float(volume),fadeDuration:0.010)
        } else { resumeScore = true }
        score = player
        scoreURL = url
        fade(outgoing,over:0.010)
    }

    func pauseMusic(_ value: Bool) {
        if value { score?.pause(); resumeScore = false }
        else if !paused { score?.play() }
        else { resumeScore = true }
    }

    func stopEffect() {
        fade(sound,over:0.300)
        sound = nil
        resumeSound = false
    }

    func playEffect(_ url: URL?, volume: Double) {
        guard let url, volume > 0, !paused else { return }
        activate()
        fade(sound,over:0.050)
        sound = try? AVAudioPlayer(contentsOf: url)
        sound?.volume = 0
        sound?.play()
        sound?.setVolume(Float(volume),fadeDuration:0.032)
    }

    func speak(_ clips: [MediaPaths.VoiceClip], speaker: String, preference: VoiceLanguage,
               settings: Preferences, originalPitch: Bool, ticket: AudioTicket,
               ended: @escaping @Sendable () -> Void) -> AudioRack.Playback? {
        stopVoice()
        currentSpeaker = speaker
        let gain = settings.effectiveVolume(speaker)
        guard !paused, gain > 0, !clips.isEmpty, !ticket.cancelled else { return nil }
        activate()
        self.ticket = ticket
        onEnd = ended
        for clip in clips {
            guard !ticket.cancelled else { break }
            let shift = originalPitch ? 0 : settings.pitch(for: speaker, language: clip.language)
            if processor == nil { processor = VoiceProcessor() }
            let duration = processor?.play(file: clip.url, semitones: shift, gain: gain, ticket:ticket) { [weak self] in
                self?.post { $0.finished(ticket) }
            }
            if let duration {
                speaking = true
                startWatchdog(duration: duration + 1, ticket: ticket)
                return AudioRack.Playback(language: clip.language, requested: preference, semitones: shift,
                                          duration: duration, usedPitchUnit: true)
            }
            if !ticket.cancelled, let fallback = try? AVAudioPlayer(contentsOf: clip.url) {
                fallback.volume = Float(gain)
                guard !ticket.cancelled, fallback.play() else { continue }
                fallbackVoice = fallback
                speaking = true
                startWatchdog(duration: fallback.duration + 0.12, ticket: ticket)
                return AudioRack.Playback(language: clip.language, requested: preference, semitones: 0,
                                          duration: fallback.duration, usedPitchUnit: false)
            }
        }
        stopVoice()
        return nil
    }

    // One scheduled timeout covers a missing engine callback or a fallback player.
    private func startWatchdog(duration: TimeInterval, ticket: AudioTicket) {
        watchdog?.cancel()
        let seconds = duration.clamped(to: 0.04 ... 3600)
        remaining = seconds
        expires = ProcessInfo.processInfo.systemUptime + seconds
        let job = DispatchWorkItem { [weak self] in
            guard let self, !self.paused else { return }
            self.finished(ticket)
        }
        watchdog = job
        queue.asyncAfter(deadline: .now() + seconds, execute: job)
    }

    private func finished(_ item: AudioTicket) {
        guard ticket === item, !item.cancelled else { return }
        let notify = onEnd
        stopVoice()
        notify?()
    }

    func stopVoice() {
        ticket = nil
        onEnd = nil
        remaining = 0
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
        flushFades()
        sessionReady = false
        resumeScore = score?.isPlaying == true
        resumeSound = sound?.isPlaying == true
        resumeVoice = speaking
        if speaking {
            remaining = max(0.04,expires - ProcessInfo.processInfo.systemUptime)
            watchdog?.cancel()
            watchdog = nil
        }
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
        if resumeVoice, speaking, let ticket {
            fallbackVoice?.play()
            processor?.resume()
            startWatchdog(duration:remaining, ticket:ticket)
        }
        resumeVoice = false
        resumeSound = false
        resumeScore = false
    }

    func stopAll() {
        stopVoice()
        flushFades()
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

    func play(file url: URL, semitones: Double, gain: Double, ticket: AudioTicket,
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
            guard !ticket.cancelled else { return nil }
            engine.prepare()
            if !engine.isRunning { try engine.start() }
            guard !ticket.cancelled else { engine.pause(); return nil }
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
