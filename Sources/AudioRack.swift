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
    private lazy var workshop = SpeechWorkshop(metrics: mixer.window)
    var localState: SpeechWorkshop.Availability { workshop.state }
    var preloadCount: Int { workshop.lookahead == 0 ? 3 : 6 }

    func configureVoice(paths: MediaPaths, changeProject: Bool = false) {
        if changeProject { mixer.window.clearSessionMetrics() }
        workshop.configure(options: SpeechOptions(), paths: paths)
    }
    var speechWindow: VoiceWindow { mixer.window }
    private var voice: AudioTicket?
    private var score: AudioTicket?
    private var effect: AudioTicket?
    private var waiter: (UUID, CheckedContinuation<Void,Never>)?
    var speaking: Bool { voice != nil }
    var didFinish: (@MainActor () -> Void)?

    func preload(_ cues: [SpeechCue], current: SpeechCue?, paths: MediaPaths) {
        let local = workshop
        mixer.window.schedule(Array(cues.prefix(3)), paths: paths) { cue, options in
            local.cached(cue, candidates: options)
        }
        local.schedule(cues, current: current, paths: paths)
    }

    func prepareReplay(_ cue: SpeechCue, paths:MediaPaths) {
        workshop.schedule([], current:cue, paths:paths)
    }

    func cancelPreload(purge: Bool = false, memoryWarning: Bool = false) {
        mixer.window.cancel(purge: purge)
        workshop.cancel(purge: purge, memoryWarning: memoryWarning)
    }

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

    func stopPreviewEffects() {
        effect?.cancel()
        mixer.post { $0.stopEffect() }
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

    func speak(_ key: String?, paths: MediaPaths?, speaker: String, preference: VoiceLanguage, cue: SpeechCue? = nil,
               settings: Preferences, channel: Int? = nil, originalPitch: Bool = false, library: Bool = false,
               prepared: @escaping @MainActor @Sendable (Playback?) -> Void) {
        stopVoice()
        guard let paths, let key = key?.clean, settings.effectiveVolume(speaker, channel:channel) > 0 else {
            prepared(nil)
            return
        }
        let next = AudioTicket()
        voice = next
        let local = workshop
        mixer.post { [weak self] driver in
            guard !next.cancelled else { return }
            let candidates: [MediaPaths.VoiceClip]
            if library {
                candidates = paths.effect(key).map { [MediaPaths.VoiceClip(url:$0,language:.ja)] } ?? []
            } else {
                let choices = paths.clips(key, preferred:preference)
                if preference == .zh, cue?.take == key, cue?.actor == speaker,
                   let generated = local.cached(cue, candidates: choices) {
                    candidates = [.init(url:generated, language:.zh)] + choices
                } else {
                    candidates = choices
                }
            }
            guard !next.cancelled else { return }
            let result = driver.speak(candidates, speaker:speaker, preference:preference,
                                      settings:settings, channel:channel, originalPitch:originalPitch, ticket:next) { [weak self] in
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
        didFinish?()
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
        cancelPreload(purge:true)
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
private final class AudioCompletion: NSObject, AVAudioPlayerDelegate, @unchecked Sendable {
    let done: @Sendable () -> Void
    init(_ done: @escaping @Sendable () -> Void) { self.done = done }
    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) { done() }
    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) { done() }
}

private final class AudioMixer: @unchecked Sendable {
    let window = VoiceWindow()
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
    private var direct: AVAudioPlayer?
    private var completion: AudioCompletion?
    private var currentChannel: Int?
    private var speed = 1.0
    private var usingProcessor = false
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
        let gain = Float(value.effectiveVolume(currentSpeaker,channel:currentChannel))
        processor?.volume = gain
        direct?.volume = gain
        guard speaking, let ticket, abs(value.playbackRate-speed)>0.001 else { return }
        let nextRate = value.playbackRate
        let seconds: Double
        if let direct {
            seconds = max(0.01,direct.duration-direct.currentTime)/nextRate + 0.20
            direct.rate = Float(nextRate)
        } else {
            let left = paused ? remaining : expires - ProcessInfo.processInfo.systemUptime
            seconds = max(0.04,left-1)*speed/nextRate+1
            processor?.setRate(nextRate)
        }
        speed = nextRate
        if paused { remaining = seconds }
        else { startWatchdog(duration:seconds,ticket:ticket) }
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
               settings: Preferences, channel:Int?, originalPitch: Bool, ticket: AudioTicket,
               ended: @escaping @Sendable () -> Void) -> AudioRack.Playback? {
        stopVoice()
        currentSpeaker = speaker
        currentChannel = channel
        speed = settings.playbackRate
        let gain = settings.effectiveVolume(speaker, channel:channel)
        guard !paused, gain > 0, !clips.isEmpty, !ticket.cancelled else { return nil }
        activate()
        self.ticket = ticket
        onEnd = ended
        for clip in clips {
            guard !ticket.cancelled else { break }
            let shift = originalPitch ? 0 : settings.pitch(for: speaker, language: clip.language)
            let done: @Sendable () -> Void = { [weak self] in
                self?.post { $0.finished(ticket) }
            }
            // Normal dialogue and music use separate, independently retained
            // native players. Start a time-pitch graph only for a real offset.
            if abs(shift) >= 0.01 {
                if processor == nil { processor = VoiceProcessor() }
                if let duration = processor?.play(file:clip.url,semitones:shift,rate:speed,
                                                   gain:gain,ticket:ticket,ended:done) {
                    usingProcessor = true
                    speaking = true
                    startWatchdog(duration:duration+1,ticket:ticket)
                    return AudioRack.Playback(language:clip.language,requested:preference,semitones:shift,
                                              duration:duration,usedPitchUnit:true)
                }
            }
            guard !ticket.cancelled else { break }
            let cached = window.take(clip.url).flatMap { try? AVAudioPlayer(data:$0) }
            guard let player = cached ?? (try? AVAudioPlayer(contentsOf:clip.url)) else { continue }
            let callback = AudioCompletion(done)
            player.delegate = callback
            player.enableRate = true
            player.rate = Float(speed)
            player.volume = Float(gain)
            #if targetEnvironment(simulator)
            player.isMeteringEnabled = ProcessInfo.processInfo.arguments.contains("-VoiceProof")
            #endif
            guard player.prepareToPlay(), !ticket.cancelled, player.play() else { continue }
            direct = player
            completion = callback
            speaking = true
            let length = player.duration/speed
            startWatchdog(duration:length+0.2,ticket:ticket)
            #if targetEnvironment(simulator)
            if player.isMeteringEnabled {
                let file = clip.language.rawValue+"-"+clip.url.deletingPathExtension().lastPathComponent
                measure(file, ticket:ticket, tries:6, warmed:cached != nil)
            }
            #endif
            return AudioRack.Playback(language:clip.language,requested:preference,semitones:0,
                                      duration:length,usedPitchUnit:false)
        }
        stopVoice()
        return nil
    }

    #if targetEnvironment(simulator)
    private func measure(_ key:String,ticket:AudioTicket,tries:Int,warmed:Bool) {
        queue.asyncAfter(deadline:.now()+0.16) { [weak self] in
            guard let self, self.ticket === ticket, let player = self.direct else { return }
            player.updateMeters()
            let level = player.averagePower(forChannel:0)
            if level > -65, player.currentTime > 0, player.isPlaying {
                let rate = Int((player.rate*100).rounded())
                let music = self.score?.isPlaying == true
                let data = "\(key)@\(rate):\(music ? "music":"solo")" + (warmed ? ":cached" : ":file")
                print("SPEECH-CHECK \(data) level \(level) time \(player.currentTime)")
                Task { @MainActor in
                    if !ticket.cancelled { InterfaceDemo.recordSpeechProof(data) }
                }
            } else if tries > 0 {
                self.measure(key,ticket:ticket,tries:tries-1,warmed:warmed)
            }
        }
    }
    #endif
    // One scheduled timeout protects against lost delegate callbacks, e.g. after a route change.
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
        direct?.delegate = nil
        direct?.stop()
        direct = nil
        completion = nil
        usingProcessor = false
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
        direct?.pause()
    }

    func resume() {
        guard paused else { return }
        paused = false
        if resumeScore || resumeSound || resumeVoice { activate() }
        if resumeScore { score?.play() }
        if resumeSound { sound?.play() }
        if resumeVoice, speaking, let ticket {
            if usingProcessor { processor?.resume() } else { direct?.play() }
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

enum VoiceTimeStretch {
    static func configure(_ unit: AVAudioUnitTimePitch, rate:Double, semitones:Double) {
        unit.overlap = 16
        unit.rate = Float(rate.clamped(to:0.5...2))
        unit.pitch = Float(semitones.clamped(to:-4...4) * 100)
        unit.bypass = false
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

    func setRate(_ rate:Double) { tuner.rate = Float(rate) }

    func play(file url: URL, semitones: Double, rate:Double, gain: Double, ticket: AudioTicket,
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
            VoiceTimeStretch.configure(tuner,rate:rate,semitones:semitones)
            source.volume = Float(gain)
            guard !ticket.cancelled else { return nil }
            engine.prepare()
            if !engine.isRunning { try engine.start() }
            guard !ticket.cancelled else { engine.pause(); return nil }
            currentFile = file
            source.scheduleFile(file, at: nil, completionCallbackType: .dataPlayedBack) { _ in ended() }
            source.play()
            return Double(file.length) / format.sampleRate / rate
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
