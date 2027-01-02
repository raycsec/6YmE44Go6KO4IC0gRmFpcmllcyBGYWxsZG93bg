import Foundation
@preconcurrency import AVFoundation
import AudioToolbox

/// Main-actor commands only post work. Files, route configuration and the
/// player graph are owned by one serial queue, outside the touch/render loop.
@MainActor
final class AudioRack {
    struct Playback: Sendable {
        let language: VoiceLanguage
        let requested: VoiceLanguage
        let semitones: Double
        /// Start-time wall duration and the unchanged source duration. A rate
        /// change must not leave the next page using the original wall time.
        let duration: TimeInterval
        let mediaDuration: TimeInterval
        let usedPitchUnit: Bool
        var pitchFallback = false
        /// Only a stream from this device or a verified local render. A
        /// packaged dub, an imported take and a same-line fallback are files.
        var isAI = false
    }

    /// Music, effects and audition playback stay active in menus. A story
    /// voice owns its player until it finishes or the reader leaves the page.
    /// The two transports share a serial queue, audio session, model and cache.
    @MainActor private final class VoiceLane {
        var ticket: AudioTicket?
        var gain: ((Preferences) -> Double)?
        var language: (actor: String, selection: VoiceLanguage, narration: Bool)?
        var muted = false
        var activationFailed = false
        var failure: String?
        var awaiting = false
        var synthesizing = false
        var stream: VoiceLanguage?
        var prepared: Playback?
        var recorded = false

    }
    // A pending decode can retain its lane for delivery. Keep the mixers
    // outside the lanes so a parked callback never owns its own player.
    private let reading=VoiceLane(), panel=VoiceLane()
    private let mixer:AudioMixer
    private let readingOutput:AudioMixer
    private var current: VoiceLane { readingSuspended ? panel : reading }
    private func output(for lane:VoiceLane) -> AudioMixer { lane === reading ? readingOutput : mixer }
    private(set) var readingSuspended = false
    private var appPaused = false
    var suspendedPlayback: Playback? { readingSuspended ? reading.prepared : nil }
    var suspendedSpeaking: Bool { readingSuspended && reading.ticket != nil }
    /// A file may have started just before the panel took focus and delivered
    /// its metadata after the switch. A stream has a separate rendering signal.
    var suspendedAudible: Bool { suspendedSpeaking && reading.recorded && !reading.muted }

    init() {
        let session = AudioMixer.Session()
        readingOutput = AudioMixer(session: session)
        mixer = AudioMixer(session: session)
    }
    private var independentChannels=false
    private lazy var workshop = SpeechWorkshop(metrics: mixer.window)
    var modelMeter: VoiceModelMeter { workshop.modelMeter }
    var localState: SpeechWorkshop.Availability { workshop.state }
    var preloadCount: Int {
        let limit = workshop.lookahead
        return limit > 0 ? min(limit,SpeechOptions.maximumPreload) : 3
    }

    func configureMix(_ mix: InitialMix?) {
        // The mixer tears down all playback. Invalidate the matching UI-side
        // requests as well, including a suspended automatic-turn waiter.
        discardSuspendedReading()
        stopVoice()
        score?.cancel()
        effect?.cancel()
        cancelAuditions()
        independentChannels=mix?.independentChannels == true
        mixer.post { $0.configureMix(mix) }
        readingOutput.post { $0.configureMix(mix) }
    }

    #if os(iOS)
    func observeVoiceState(_ changed:(@MainActor @Sendable () -> Void)?) {
        workshop.observeState(changed)
    }
    #endif

    func configureVoice(paths: MediaPaths, changeProject: Bool = false) {
        if changeProject {
            mixer.window.cancel(purge:true)
            mixer.window.clearSessionMetrics()
            #if os(iOS) // VoiceTrial
            trialTiming=nil
            trialStreamed=false
            #endif
        }
        let continuing = !changeProject && (appPaused || readingSuspended) && (reading.awaiting || panel.awaiting)
        let retired = workshop.configure(options: SpeechOptions(), paths: paths, resumingDemand:continuing)
        if retired {
            if reading.awaiting { cancelVoice(in:reading) }
            if panel.awaiting { cancelVoice(in:panel) }
        }
    }
    var speechWindow: VoiceWindow { mixer.window }
    func localSpeechStorage(clear:Set<SpeechStorageKind> = []) async -> SpeechStorageReport {
        if clear.isEmpty { return await workshop.storageUsage() }
        if !clear.isEmpty {
            stopVoice()
            if readingSuspended { cancelVoice(in:reading) }
            mixer.window.cancel(purge:true)
        }
        let session = mixer.window.currentMetricSession
        let report = await workshop.storage(clear:clear)
        // A producer may have finished between the initial purge and its cancellation.
        // The serialized storage reply is the barrier. Never clear a newer project's window.
        if clear.contains(.renders), !report.busy, mixer.window.currentMetricSession == session {
            mixer.window.cancel(purge:true)
            mixer.window.clearSessionMetrics()
        }
        return report
    }
    private var voice: AudioTicket? { current.ticket }
    private var score: AudioTicket?
    private var effect: AudioTicket?
    private var auditionEffect: AudioTicket?
    private var auditionMusic: AudioTicket?
    #if os(iOS) // VoiceTrial
    private var trialRequest: TrialRequest?
    private(set) var trialTiming: VoiceTrialTiming?
    private(set) var trialStreamed=false
    #endif
    private var waiter: (UUID, CheckedContinuation<Void,Never>)?
    var speaking: Bool { voice != nil }
    // A live ticket may be waiting for I/O, paused, or following a muted
    // channel. Keep the playback clock independent of the visible indicator.
    var voiceMuted: Bool { current.muted }
    var voiceActivationFailed: Bool { current.activationFailed }
    var voiceFailure: String? { current.failure }
    var synthesizingNarration: Bool { current.synthesizing }
    var didChangeLiveActivity: (@MainActor (String,Bool) -> Void)?
    var streamingLanguage: VoiceLanguage? { current.stream }
    func streamingPosition(for cycle:UInt64) async -> Double? {
        #if os(iOS) // LiveVoice
        guard streamingLanguage != nil, let item=voice, voiceCycle == cycle, !Task.isCancelled else { return nil }
        let position:Double? = await withCheckedContinuation { c in
            output(for:current).post { c.resume(returning:$0.liveTime(item)) }
        }
        guard item === voice, voiceCycle == cycle, !item.cancelled, !Task.isCancelled else { return nil }
        return position
        #else
        return nil
        #endif
    }

    private(set) var voiceCycle: UInt64 = 0

    /// Visible captions and the optional progress indicator sample the same
    /// source. Silent playback can still have an active transport clock.
    func voicePosition(for cycle:UInt64, includeMuted:Bool = false) async -> (seconds:Double, duration:Double, rate:Double)? {
        guard let active=voice, cycle==voiceCycle, includeMuted || !voiceMuted, !Task.isCancelled else { return nil }
        let value: (seconds:Double, duration:Double, rate:Double)? = await withCheckedContinuation { response in
            output(for:current).post { driver in response.resume(returning:driver.voicePosition(for:active)) }
        }
        guard active === voice, cycle == voiceCycle, !active.cancelled, includeMuted || !voiceMuted, !Task.isCancelled else { return nil }
        return value
    }

    var didRestoreDirect: (@MainActor () -> Void)?
    var didFinish: (@MainActor () -> Void)?

    var canPredict: Bool { workshop.lookahead > 0 }

    func preload(_ plan: VoiceRoutePreview, paths: MediaPaths) {
        let local = workshop
        mixer.window.schedule(plan.files, paths: paths) { cue, options in
            local.cached(cue, candidates: options, paths:paths)
        }
        local.schedule(plan.predictions, current: plan.current, paths: paths)
    }

    func setAutomaticReading(_ active:Bool) {
        readingOutput.post { $0.setAutomaticReading(active) }
    }

    func mayReplay(_ permit:SpeechPermit) -> Bool { workshop.mayReplay(permit) }

    func replayCacheCheck() -> @Sendable (SpeechCue,MediaPaths) -> Bool {
        let local = workshop
        return { cue, paths in
            guard cue.requiresSynthesis, let permit = cue.permit, local.mayReplay(permit),
                  let output = local.cached(cue,candidates:[],paths:paths) else { return false }
            return cue.roleReference?.caseInsensitiveCompare(output.deletingPathExtension().lastPathComponent) != .orderedSame
        }
    }

    func prepareReplay(_ cue: SpeechCue, paths:MediaPaths) {
        workshop.schedule([], current:cue, paths:paths)
    }

    func cancelPreload(purge: Bool = false, memoryWarning: Bool = false) {
        mixer.window.cancel(purge: purge)
        let keep = (reading.awaiting || panel.awaiting) && !memoryWarning && (!purge || appPaused || readingSuspended)
        if !keep {
            if reading.awaiting { cancelVoice(in:reading) }
            if panel.awaiting { cancelVoice(in:panel) }
        }
        workshop.cancel(purge: purge, memoryWarning: memoryWarning, preservingDemand:keep)
    }

    // An automatic file refresh can change the language for the next
    // request without replacing a take already in progress on this page.
    func keepStartedLanguage(onRead value:Preferences) {
        for lane in [reading,panel] {
            if let active=lane.language { lane.language?.selection=value.speechLanguage(for:active.actor) }
        }
    }

    func volumes(_ value: Preferences) {
        #if os(iOS) // VoiceTrial
        if trialRequest != nil {
            if value.volume <= 0 { endTrial(.failed(.muted)) }
            else {
                trialRequest?.volume=value.volume
                trialRequest?.ticket.updateRequestedLevel(value.volume)
            }
        }
        #endif
        for lane in [reading,panel] {
            if let active=lane.language,
               (active.narration && value.narrationMode == .off) ||
               value.speechLanguage(for:active.actor) != active.selection {
                // A different language is an intentional source change.
                cancelVoice(in:lane)
            }
            let level=lane.gain?(value) ?? 1
            lane.ticket?.updateRequestedLevel(level)
            lane.muted = level <= 0
            if lane === panel || lane.ticket != nil { output(for:lane).post { $0.volumes(value) } }
        }
    }

    func playScore(_ id: String?, paths: MediaPaths?, volume: Double,
                   started: (@MainActor @Sendable (Bool) -> Void)? = nil) {
        requestScore(id,paths:paths,volume:volume,restoring:false,started:started)
    }

    func restoreScore(_ id:String?, paths:MediaPaths?, volume:Double) {
        requestScore(id,paths:paths,volume:volume,restoring:true,started:nil)
    }

    private func requestScore(_ id:String?, paths:MediaPaths?, volume:Double, restoring:Bool,
                              started:(@MainActor @Sendable (Bool) -> Void)?) {
        score?.cancel()
        let next = AudioTicket()
        score = next
        mixer.post { [weak self] driver in
            guard !next.cancelled else { return }
            let url = paths?.backgroundTrack(id)
            guard !next.cancelled else { return }
            // A score can fail well after prepareToPlay, including on resume.
            // Recheck on the main actor so an old failure cannot clear a new row.
            if let started {
                driver.scoreChanged = { [weak self] success in
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.score === next, !next.cancelled else { return }
                        started(success)
                    }
                }
            } else { driver.scoreChanged = nil }
            driver.playScore(url, volume: volume, restoring:restoring)
        }
    }

    func fadeCredits(_ tail: CreditFade, volume: Double) {
        guard let ticket = score else { return }
        mixer.post { driver in
            guard !ticket.cancelled else { return }
            driver.fadeCredits(tail,volume:volume)
        }
    }

    /// Explicit Stop in the music room is ordered before a subsequent Play.
    /// Unlike rapid scene changes it must not be coalesced with the next selection.
    func stopScore() {
        score?.cancel()
        score = nil
        mixer.post { driver in
            driver.scoreChanged = nil
            driver.playScore(nil, volume:0)
        }
    }

    /// Script stop commands are instantaneous. Use only a short de-click
    /// ramp here, distinct from leaving a preview screen.
    func stopSceneEffect(over duration:TimeInterval = 0.006) {
        effect?.cancel()
        effect = nil
        mixer.post { $0.stopEffect(over:duration) }
    }

    private func cancelAuditions() {
        auditionEffect?.cancel()
        auditionMusic?.cancel()
        auditionEffect=nil
        auditionMusic=nil
    }

    func stopSettingsAuditions() {
        #if os(iOS) // VoiceTrial
        cancelVoiceTrial()
        #endif
        cancelAuditions()
        mixer.post { $0.stopSettingsAuditions() }
    }

    func audition(_ key:String, music:Bool, paths:MediaPaths, volume:Double,
                  started:@escaping @MainActor @Sendable ()->Void,
                  completed:@escaping @MainActor @Sendable (_ active:Bool,_ failed:Bool)->Void) {
        #if os(iOS) // VoiceTrial
        cancelVoiceTrial()
        #endif
        let ticket=AudioTicket()
        if music {
            auditionMusic?.cancel()
            auditionMusic=ticket
        } else {
            auditionEffect?.cancel()
            auditionEffect=ticket
        }
        mixer.post { [weak self] driver in
            guard !ticket.cancelled else { return }
            let url=music ? paths.backgroundTrack(key) : paths.effect(key)
            let accepted = driver.audition(url,music:music,volume:volume,ticket:ticket) { [weak self] failed in
                DispatchQueue.main.async { [weak self] in
                    guard let self,!ticket.cancelled,
                          (music ? self.auditionMusic : self.auditionEffect) === ticket else { return }
                    ticket.cancel()
                    if music { self.auditionMusic=nil } else { self.auditionEffect=nil }
                    completed(self.auditionMusic != nil || self.auditionEffect != nil,failed)
                }
            }
            // A terminal callback can report another bus still playing. It
            // cannot confirm the start of this particular sample.
            guard accepted, !ticket.cancelled else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, !ticket.cancelled,
                      (music ? self.auditionMusic : self.auditionEffect) === ticket else { return }
                started()
            }
        }
    }

    func pauseMusic(_ paused: Bool) { mixer.post { $0.pauseMusic(paused) } }

    func playTitleEffect(_ key: String, paths: MediaPaths, volume: Double) {
        guard volume > 0 else { return }
        mixer.post { driver in
            guard let url = paths.effect(key) else { return }
            driver.playTitleEffect(url, volume: volume)
        }
    }

    func playEffect(_ key: String?, paths: MediaPaths, volume: Double) {
        // Missing cues inherit the current ambience, including a queued start.
        // The empty string is the script's explicit stop command.
        guard let key else { return }
        if key.isEmpty { stopSceneEffect(over:0.300); return }
        guard key.clean != nil else { return }
        effect?.cancel()
        let next = AudioTicket()
        effect = next
        mixer.post { driver in
            guard !next.cancelled else { return }
            let url = paths.effect(key)
            if !next.cancelled { driver.playEffect(url, volume: volume) }
        }
    }

    /// The logo call and master-volume test use the original voice bus, not
    /// the effects slider, a role channel, a translated take or a playback rate.
    func playSystemVoice(_ key:String, paths:MediaPaths, settings:Preferences,
                         source:ListeningClip.Source = .effect,
                         prepared:@escaping @MainActor @Sendable (Playback?) -> Void) {
        speak(key,paths:paths,speaker:"",preference:.ja,settings:settings,
              originalPitch:true,library:true,librarySource:source,prepared:prepared)
    }

    typealias RecordingRecovery = @MainActor @Sendable ([VoiceWindow.Version]) -> (SpeechCue, Preferences)?

    func speak(_ key: String?, paths: MediaPaths?, speaker: String, preference: VoiceLanguage, cue: SpeechCue? = nil,
               settings: Preferences, channel: Int? = nil, originalPitch: Bool = false, library: Bool = false,
               effectPreview: Bool = false, librarySource: ListeningClip.Source = .effect,
               recovery: RecordingRecovery? = nil,
               prepared: @escaping @MainActor @Sendable (Playback?) -> Void) {
        stopVoice()
        let lane = current
        lane.activationFailed = false
        lane.failure = nil
        let gain: (Preferences) -> Double = { [independentChannels] settings in
            effectPreview ? settings.effectVolume
                : settings.effectiveVolume(speaker,channel:channel,reference:library,independent:independentChannels)
        }
        guard let paths, let key = key?.clean, gain(settings) > 0 else {
            prepared(nil)
            return
        }
        if !library, let cue, cue.requiresSynthesis || cue.permit != nil {
            // Never play the reference (a different sentence). A missing
            // role line and a narrator have independent language controls.
            guard !cue.isNarration || settings.narrationMode != .off, cue.take == key,
                  cue.actor == speaker, cue.language == preference else {
                prepared(nil)
                return
            }
            if let permit=cue.permit {
                guard permit.take == key, permit.actor == speaker, permit.id == cue.id else {
                    prepared(nil)
                    return
                }
            }
            if let reference=cue.roleReference {
                guard !cue.isNarration, !reference.isEmpty,
                      reference.caseInsensitiveCompare(key) != .orderedSame,
                      cue.permit != nil else {
                    prepared(nil)
                    return
                }
            }
        }
        // A recorded or cached line can also outlive a language change.
        // Track its effective setting, not an explicit preview override.
        if !library, let cue, cue.take == key, cue.actor == speaker, cue.language == preference {
            lane.language = (speaker,settings.speechLanguage(for:speaker),cue.isNarration)
        }
        let next = AudioTicket()
        lane.gain = gain
        voiceCycle &+= 1
        lane.ticket = next
        submit(key,paths:paths,speaker:speaker,preference:preference,cue:cue,settings:settings,
               channel:channel,originalPitch:originalPitch,library:library,effectPreview:effectPreview,
               librarySource:librarySource,ticket:next,recovery:recovery,prepared:prepared)
    }

    // Recovery retains the original ticket, waiters and cancellation boundary.
    private func submit(_ key:String, paths:MediaPaths, speaker:String, preference:VoiceLanguage,
                        cue:SpeechCue?, settings:Preferences, channel:Int?, originalPitch:Bool,
                        library:Bool, effectPreview:Bool, librarySource:ListeningClip.Source,
                        ticket next:AudioTicket, recovery:RecordingRecovery?,
                        prepared:@escaping @MainActor @Sendable (Playback?) -> Void) {
        let lane = current
        let mixer = output(for:lane)
        let local = workshop
        @Sendable func authored(_ item: SpeechCue) -> [MediaPaths.VoiceClip] {
            let options=item.clips(in:paths)
            // The rejection is scoped to the target language. A same-line
            // original can still supply timbre and is the last playback choice.
            if item.rejected != nil { return options.filter { $0.language != item.language } }
            guard item.roleReference != nil else { return options }
            return options.filter {
                $0.language == item.language && $0.url.deletingPathExtension().lastPathComponent == item.take
            }
        }
        @Sendable func alternate(_ item: SpeechCue) -> [MediaPaths.VoiceClip] {
            guard item.take == key, item.actor == speaker, item.language == preference,
                  preference == .ja, let chinese=item.sameLineChinese else { return [] }
            return paths.clips(chinese,preferred:.zh,allowJapaneseFallback:false)
        }
        @Sendable func playable(_ item: SpeechCue, _ clips: [MediaPaths.VoiceClip]) -> [MediaPaths.VoiceClip] {
            // Never pass the other language's fallback into synthesis. Keep
            // it available to the player if the local file fails to decode.
            clips.isEmpty ? alternate(item) : clips
        }
        @Sendable func cached(_ item: SpeechCue, _ options: [MediaPaths.VoiceClip]) -> URL? {
            guard item.language == preference, item.take == key, item.actor == speaker,
                  item.permit != nil,
                  !options.contains(where: { $0.language == preference }) else { return nil }
            let epoch = mixer.window.currentMetricSession
            let file = local.cached(item,candidates:options,paths:paths,holding:next.generated)
            if next.firstRenderLookup() {
                mixer.window.recordRenderLookup(hit:file != nil,forSession:epoch)
            }
            guard let rendered=file else { return nil }
            if let reference=item.roleReference,
               rendered.deletingPathExtension().lastPathComponent.caseInsensitiveCompare(reference) == .orderedSame {
                return nil
            }
            return rendered
        }
        let launch: @Sendable (AudioMixer, Preferences, [MediaPaths.VoiceClip]?) -> Void = { [weak self] driver, settings, resolved in
            guard !next.cancelled else { return }
            let candidates: [MediaPaths.VoiceClip]
            if let cue, !cue.recordingStillRejected(in:paths) {
                next.record(.decode)
                candidates=[]
            } else if let resolved {
                candidates=resolved
            } else if library {
                switch librarySource {
                case .effect:
                    candidates = paths.effect(key).map { [MediaPaths.VoiceClip(url:$0,language:.ja)] } ?? []
                case .voiceJA:
                    candidates = paths.clips(key,preferred:.ja)
                case .bonusWAV:
                    candidates = paths.bonus(key).map { [MediaPaths.VoiceClip(url:$0,language:.ja)] } ?? []
                }
            } else {
                let choices: [MediaPaths.VoiceClip]
                if let cue, cue.take == key && cue.language == preference { choices=authored(cue) }
                else { choices=paths.clips(key, preferred:preference) }
                if let cue, let generated=cached(cue,choices) {
                    candidates = [.init(url:generated, language:cue.language)] + playable(cue,choices)
                } else if let cue {
                    candidates = playable(cue,choices)
                } else {
                    candidates = choices
                }
            }
            guard !next.cancelled else { return }
            let noPrediction = candidates.isEmpty && cue?.permit != nil
            // The mixer produces the prepared result before its terminal callback.
            // Keep that order on the main queue, including very short clips and
            // failed fallback takes. Independent tasks can overtake one another.
            let publish: @Sendable (Playback?) -> Void = { [weak self, weak driver] result in
                let refused = result == nil && driver?.voiceActivationFailed == true
                let failed = result == nil && !refused ? driver?.takeInvalidRecording(ticket:next) : nil
                DispatchQueue.main.async { [weak self] in
                    guard let self, lane.ticket === next, !next.cancelled else { return }
                    if let failed {
                        if self.current === lane, !lane.muted, let (retry,latest) = recovery?(failed),
                           retry.id == cue?.id, retry.actor == speaker, retry.language == preference,
                           retry.take == key, retry.rejected == failed, let permit=retry.permit,
                           permit.id == retry.id, permit.actor == speaker, permit.take == key {
                            self.submit(key,paths:paths,speaker:speaker,preference:preference,cue:retry,
                                settings:latest,channel:channel,originalPitch:originalPitch,library:false,
                                effectPreview:false,librarySource:librarySource,ticket:next,
                                recovery:nil,prepared:prepared)
                            return
                        }
                        next.record(.decode)
                    }
                    lane.activationFailed = refused
                    lane.awaiting = false
                    lane.synthesizing = false
                    lane.prepared = result
                    lane.recorded = result != nil
                    if noPrediction && !lane.muted { next.record(.unavailable) }
                    if result == nil { self.finish(next) }
                    if self.current === lane { prepared(result) }
                }
            }
            let checkRecording = !library && !effectPreview && recovery != nil &&
                cue?.canRetryRecording == true && cue?.actor == speaker && cue?.take == key &&
                cue?.language == preference && candidates.contains { $0.language == preference } &&
                candidates.allSatisfy {
                    $0.language != preference || ($0.url.deletingPathExtension().lastPathComponent == key &&
                                                 !next.generated.holds($0.url))
                }
            let result = driver.speak(candidates, speaker:speaker, preference:preference,
                                      settings:settings, channel:channel, originalPitch:originalPitch, ticket:next,
                                      library:library, effectPreview:effectPreview, librarySource:librarySource,
                                      rejected:checkRecording ? [] : nil,update:publish) { [weak self] in
                DispatchQueue.main.async { [weak self] in self?.finish(next) }
            }
            publish(result)
        }
        // Never block the mixer behind a Core ML prediction. A real voice ticket
        // owns the request, and no playback event is sent before a file is ready.
        if !library, !effectPreview, let cue, cue.permit != nil, cue.take == key,
           cue.actor == speaker, cue.language == preference {
            lane.awaiting = true
            mixer.post { driver in
                guard !next.cancelled else { return }
                guard cue.recordingStillRejected(in:paths) else {
                    launch(driver,settings,[])
                    return
                }
                let options = authored(cue)
                if options.contains(where:{ $0.language == preference }) {
                    launch(driver,settings,options)
                } else if let file=cached(cue,options) {
                    // The file's generation was already verified off the mixer.
                    // Resolve it only once and play the exact warm result.
                    launch(driver,settings,[.init(url:file,language:cue.language)] + playable(cue,options))
                } else if let reference = cue.roleReference, !paths.hasRoleReference(reference) {
                    let fallback = playable(cue,options)
                    if cue.rejected != nil && fallback.isEmpty { next.record(.decode) }
                    launch(driver,settings,fallback)
                } else {
                    // Explicit replay and manual reading have the same source
                    // priority as auto. The clock alone changes with the mode.
                    driver.reserveNarration(next, settings:settings, started:{ seconds in
                        if next.usedPrediction { local.recordNarrationStart(cue,after:seconds) }
                    }) { [weak self] mixer,latest in
                        // A same-line recording remains a valid fallback. A
                        // different line used only for timbre is never audible.
                        guard !next.cancelled else { return }
                        let fallback = playable(cue,authored(cue))
                        if !fallback.isEmpty {
                            launch(mixer,latest,fallback)
                            return
                        }
                        DispatchQueue.main.async { [weak self] in
                            guard let self, lane.ticket === next, !next.cancelled else { return }
                            next.cancel()
                            self.finish(next,reason:.timeout)
                            if self.current === lane { prepared(nil) }
                        }
                    }
                    let stream: (@Sendable ([Float]) -> Void)?
                    let onMixerHead: (@Sendable ([Float]) -> Void)?
                    let validated: (@Sendable () -> Void)?
                    #if os(iOS) // LiveVoice
                    do {
                        // Both entry points run this same guarded operation on
                        // the mixer. Only resolveNarration's inline handoff is
                        // already on it. Producer callbacks always enqueue.
                        let offer: @Sendable (AudioMixer,[Float]) -> Void = { [weak self] mixer,frames in
                            guard !next.cancelled else { return }
                            if cue.rejected != nil, mixer.awaitingFirstSample(next),
                               !cue.recordingStillRejected(in:paths) {
                                // An edit changed the source while the replacement was rendering.
                                // Never start the obsolete stream or replay the refused URL.
                                next.cancel()
                                mixer.stopVoice()
                                DispatchQueue.main.async { [weak self] in
                                    guard let self, lane.ticket === next else { return }
                                    self.finish(next,reason:.decode)
                                    if self.current === lane { prepared(nil) }
                                }
                                return
                            }
                            if cue.rejected == nil, mixer.awaitingFirstSample(next),
                               paths.voiceClip(key,language:preference) != nil {
                                // A recording arrived while Core ML was loading.
                                // Give it precedence only before the stream starts.
                                mixer.deliverNarration(next) { launch($0,$1,nil) }
                                return
                            }
                            mixer.offerFrames(frames,for:next,speaker:speaker,channel:channel,
                                language:preference,originalPitch:originalPitch,activity:{ [weak self] playing in
                                    DispatchQueue.main.async { [weak self] in
                                        guard let self, lane.ticket === next, !next.cancelled else { return }
                                        if lane.awaiting { lane.stream=preference }
                                        if self.current === lane { self.didChangeLiveActivity?(cue.id,playing) }
                                    }
                                },prepared:{ [weak self] playback in
                                    DispatchQueue.main.async { [weak self] in
                                        guard let self,lane.ticket === next,!next.cancelled else { return }
                                        lane.awaiting=false
                                        lane.synthesizing=false
                                        lane.prepared=playback
                                        // Keep the stream marker for the synchronous metadata
                                        // callback. Only renderer activity can resume hidden text.
                                        if self.current === lane { prepared(playback) }
                                        if lane.ticket === next { lane.stream=nil }
                                    }
                                },ended:{ [weak self] in
                                    DispatchQueue.main.async { [weak self] in self?.finish(next) }
                                })
                        }
                        onMixerHead = { [weak driver] frames in if let driver { offer(driver,frames) } }
                        stream = { [weak driver] frames in
                            guard let driver, !next.cancelled else { return }
                            driver.post { offer($0,frames) }
                        }
                        validated = { [weak driver] in if !next.cancelled { driver?.post { $0.validateFrames(next) } } }
                    }
                    #else
                    stream=nil; validated=nil; onMixerHead=nil
                    #endif
                    driver.requestSynthesis(next) { [weak driver] in
                        guard let driver else { return }
                        local.resolveNarration(cue, paths:paths, stopped:{ next.cancelled },
                                               stream:stream,validated:validated,onMixerHead:onMixerHead,
                                               progress:{ running in
                            if running { next.notePrediction(.rendering) }
                            DispatchQueue.main.async {
                                guard lane.ticket === next,lane.awaiting,!next.cancelled else { return }
                                lane.synthesizing=running
                            }
                        }) {
                            driver.post { mixer in
                                defer { mixer.endSynthesis(next) }
                                guard !next.cancelled else { return }
                                mixer.deliverNarration(next) { launch($0,$1,nil) }
                            }
                        }
                    }
                }
            }
        } else {
            mixer.post { launch($0,settings,nil) }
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

    private func finish(_ ticket: AudioTicket, reason: AudioTicket.Failure? = nil) {
        let lane = reading.ticket === ticket ? reading : panel
        guard lane.ticket === ticket else { return }
        lane.ticket = nil
        // A manual stop can overtake a queued mixer failure. Do not attach
        // the older error to a replacement cue, even when both share an ID.
        let failure = reason ?? (ticket.cancelled ? nil : ticket.failure)
        lane.failure = failure?.rawValue
        #if canImport(CryptoKit)
        if failure == .unavailable {
            let state = localState
            if state == .absent || state == .invalid { lane.failure = state.importHint }
        }
        #endif
        lane.gain = nil
        lane.language = nil
        lane.muted = false
        lane.awaiting = false
        lane.synthesizing = false
        lane.stream = nil
        lane.prepared = nil
        lane.recorded = false
        guard lane === current else { return }
        releaseWaiter()
        didFinish?()
    }

    func stopVoice() {
        #if os(iOS) // VoiceTrial
        cancelVoiceTrial()
        #endif
        cancelVoice(in:current)
    }

    private func cancelVoice(in lane:VoiceLane) {
        guard let old = lane.ticket else { return }
        old.cancel()
        output(for:lane).post { $0.stopVoice() }
        finish(old)
    }

    /// Opening a reader panel must not stop the cue, run down its automatic
    /// wait, silence BGM, or let a history preview impersonate that cue.
    /// A second suspension (e.g. app backgrounding) is an independent hold.
    func setReadingSuspended(_ held:Bool) {
        guard held != readingSuspended else { return }
        if held {
            mixer.post { $0.beginScoreVisit() }
            readingOutput.post { $0.pause(keepingSession:true) }
        } else {
            stopVoice()
            mixer.post { $0.endScoreVisit() }
        }
        readingSuspended = held
        voiceCycle &+= 1
        releaseWaiter()
        if !held && !appPaused { resumeOutput(readingOutput) }
    }

    /// Destructive navigation invalidates both takes before relinquishing
    /// the panel. Never briefly restart the old page on the way to a new one.
    func discardSuspendedReading() {
        guard readingSuspended else { return }
        cancelVoice(in:reading)
        mixer.post { $0.discardScoreVisit() }
        setReadingSuspended(false)
    }

    func pause() {
        appPaused=true
        #if os(iOS) // VoiceTrial
        cancelVoiceTrial()
        #endif
        cancelAuditions()
        let local = workshop
        mixer.post { driver in
            local.setNarrationPaused(true)
            driver.pause()
        }
        readingOutput.post { $0.pause() }
    }

    func resume() {
        appPaused=false
        let local = workshop
        mixer.post { _ in local.setNarrationPaused(false) }
        resumeOutput(mixer)
        if !readingSuspended { resumeOutput(readingOutput) }
    }

    private func resumeOutput(_ output:AudioMixer) {
        output.post { [weak self] driver in
            guard let restored = driver.resume() else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.voice === restored, !restored.cancelled else { return }
                self.didRestoreDirect?()
            }
        }
    }

    /// Ask the system for a fresh, mixable session. This probe never starts
    /// players. Only the caller knows whether a parked take may be resumed.
    func checkSession(_ reply: @escaping @MainActor @Sendable (Bool) -> Void) {
        mixer.post { driver in
            let ready = driver.checkSession()
            DispatchQueue.main.async { reply(ready) }
        }
    }

    func resetOutput() {
        stopAll()
        mixer.post { $0.discardOutput() }
    }

    func routeChanged() {
        mixer.post { $0.routeChanged() }
        readingOutput.post { $0.routeChanged() }
    }

    func engineChanged(_ engine: AVAudioEngine) {
        let identity = ObjectIdentifier(engine)
        mixer.post { $0.engineChanged(identity) }
        readingOutput.post { $0.engineChanged(identity) }
    }

    func stopPanelOutput() {
        stopVoice()
        score?.cancel()
        score=nil
        effect?.cancel()
        effect=nil
        cancelAuditions()
        mixer.post { $0.stopAll() }
    }

    func stopAll() {
        discardSuspendedReading()
        stopPanelOutput()
        readingOutput.post { $0.stopAll() }
        mixer.post { $0.discardScoreVisit() }
        cancelPreload(purge:true)
    }
}

/// Tickets can be invalidated while the worker is opening a file.
private final class AudioTicket: @unchecked Sendable {
    enum Failure: String {
        case timeout = "等待合成超时，请重试"
        case unavailable = "未取得本句的合成语音，请重试"
        case interrupted = "语音播放中断，请重试"
        case decode = "语音解码失败，请重试"
        case unplayable = "无法播放这段录音"
        case stalled = "语音播放停滞，请重试"
    }
    private let lock = NSLock()
    private var invalid = false
    private var problem: Failure?
    let generated = VoiceRenderUse()
    private var queriedRender = false
    func firstRenderLookup() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !invalid, !queriedRender else { return false }
        queriedRender = true
        return true
    }

    // The mixer can be blocked in AVAudioEngine.start while the UI changes
    // the level. Keep the newest request on this ticket, never on the player
    // of a subsequent story line or audition.
    private var requestedLevel:Double?
    func updateRequestedLevel(_ value:Double) {
        lock.lock()
        defer { lock.unlock() }
        guard !invalid else { return }
        requestedLevel=value
    }
    /// A resumed graph already owns a calibrated level. Do not divide or
    /// apply the calibration twice when there has been no new slider input.
    func resumeLevel(_ previous:Float, scale:Double) -> Float? {
        lock.lock()
        defer { lock.unlock() }
        guard !invalid else { return nil }
        return requestedLevel.map { Float($0 * scale) } ?? previous
    }
    func requestedLevel(or initial:Double) -> Double {
        lock.lock()
        defer { lock.unlock() }
        return invalid ? 0 : (requestedLevel ?? initial)
    }
    // The worker can revalidate a disk hit or find an imported take during
    // preparation. Neither should shorten the next cold synthesis deadline.
    enum Prediction { case rendering, selected }
    private var prediction: Prediction?
    func notePrediction(_ stage: Prediction) {
        lock.lock()
        defer { lock.unlock() }
        guard !invalid else { return }
        switch (prediction,stage) {
        case (nil,.rendering), (.rendering,.selected): prediction=stage
        default: break
        }
    }
    var usedPrediction: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !invalid && prediction == .selected
    }
    var failure: Failure? {
        lock.lock()
        defer { lock.unlock() }
        return problem
    }
    func record(_ failure: Failure) {
        lock.lock()
        if !invalid && problem == nil { problem=failure }
        lock.unlock()
    }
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
    private let failed: @Sendable () -> Void
    init(_ done: @escaping @Sendable () -> Void, failed:(@Sendable () -> Void)? = nil) {
        self.done=done
        self.failed=failed ?? done
    }
    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        if flag { done() } else { failed() }
    }
    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) { failed() }
    func reportLostTransport() { failed() }
}

/// Only allocated for an explicit sample. Closing settings must never stop
/// ambient scene audio. A music sample borrows focus, not the score player.
private final class SettingsAudition {
    private var music: AVAudioPlayer?
    private var effect: AVAudioPlayer?
    private var musicCallback:AudioCompletion?
    private var effectCallback:AudioCompletion?
    private weak var suspended: AVAudioPlayer?
    private var musicGain=1.0, effectGain=1.0

    func play(_ url:URL, music isMusic:Bool, volume:Double, gain:Double,
              score:AVAudioPlayer?, ticket:AudioTicket, callback:AudioCompletion) -> Bool {
        guard !ticket.cancelled, volume>0 else { return false }
        let current=isMusic ? music : effect
        if isMusic, current?.url==url, current?.isPlaying==true {
            musicGain=gain
            current?.volume=Float(volume*gain)
            musicCallback=callback
            current?.delegate=callback
            return true
        }
        guard let sample=try? AVAudioPlayer(contentsOf:url), sample.duration>0,
              sample.prepareToPlay(), !ticket.cancelled else { return false }
        sample.delegate=callback
        sample.numberOfLoops=isMusic ? -1 : 0
        sample.volume=Float(volume*gain)
        guard sample.play() else { return false }
        guard !ticket.cancelled else { sample.stop(); return false }
        current?.delegate=nil
        current?.stop()
        if isMusic {
            if score?.isPlaying==true {
                suspended=score
                score?.pause()
            }
            music=sample
            musicCallback=callback
            musicGain=gain
        } else {
            effect=sample
            effectCallback=callback
            effectGain=gain
        }
        return true
    }

    func volumes(music value:Double,effect level:Double) {
        music?.volume=Float(value*musicGain)
        effect?.volume=Float(level*effectGain)
    }

    func holds(_ player:AVAudioPlayer) -> Bool { suspended === player }

    /// A music preview borrows the score bus. Resuming the score while it
    /// is borrowed changes the desired state, never starts a second track.
    func deferScore(_ player:AVAudioPlayer?) -> Bool {
        guard let player, music?.isPlaying == true else { return false }
        suspended=player
        return true
    }

    func replaceScore() {
        let previous=musicCallback
        stopMusic()
        previous?.done()
    }

    var routeCallbacks: (music:AudioCompletion?,effect:AudioCompletion?) { (musicCallback,effectCallback) }

    /// A looping sample cannot naturally finish. Release the loan without
    /// starting the old score on a new output. A short effect may have
    /// finished normally while the route notification was in flight.
    func settleAfterRoute(_ previous:(music:AudioCompletion?,effect:AudioCompletion?)) {
        if let callback=previous.music, callback === musicCallback, music?.isPlaying == false {
            suspended=nil
            callback.reportLostTransport()
        }
        if let callback=previous.effect, callback === effectCallback, effect?.isPlaying == false {
            callback.done()
        }
    }

    @discardableResult
    func stopMusic(score:AVAudioPlayer?=nil) -> Bool {
        let resume=suspended != nil && suspended === score
        music?.delegate=nil
        music?.stop()
        music=nil
        musicCallback=nil
        suspended=nil
        return resume
    }

    func stopEffect() {
        effect?.delegate=nil
        effect?.stop()
        effect=nil
        effectCallback=nil
    }

    @discardableResult
    func stop(score:AVAudioPlayer?=nil) -> Bool {
        stopEffect()
        return stopMusic(score:score)
    }
}

private final class AudioMixer: @unchecked Sendable {
    private let settingsAudition=SettingsAudition()
    #if os(iOS) // VoiceTrial
    private var trialOutput: TrialOutput?
    #if os(iOS) // LiveVoice
    private var liveTrial:LiveTrial?
    private var blockedTrial:AudioTicket?
    // The stream may finish/fail while its main-actor notification is pending.
    // A complete AAC arriving in that interval cannot replay the same ticket.
    private var committedTrial:AudioTicket?
    #endif
    #endif
    /// One owner for the device and expensive worker state. This state is
    /// accessed only from queue, except for the thread-safe window.
    final class Session: @unchecked Sendable {
        let queue = DispatchQueue(label:"reader.audio", qos:.userInitiated)
        let window = VoiceWindow()
        var active = false
        var processors = VoiceProcessor.Pool()
        #if targetEnvironment(simulator)
        weak var music: AVAudioPlayer?
        #endif
        var rendering: AudioTicket?
        var waiting: (ticket:AudioTicket, start:@Sendable () -> Void)?
    }

    private let session: Session
    init(session:Session = Session()) { self.session = session }
    var window: VoiceWindow { session.window }
    private var queue: DispatchQueue { session.queue }
    private var sessionReady: Bool {
        get { session.active }
        set { session.active = newValue }
    }
    private var processors: VoiceProcessor.Pool { session.processors }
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
    private var scoreVersion: VoiceWindow.Version?
    private struct ScorePosition {
        let version: VoiceWindow.Version
        let seconds: TimeInterval
    }
    private var scoreVisit = false
    private weak var visitScore: AVAudioPlayer?
    private var displacedScore: ScorePosition?
    private var scoreExpected = false
    private var scoreCompletion: AudioCompletion?
    private var scoreAttempt: UInt64 = 0
    var scoreChanged: (@Sendable (Bool) -> Void)?
    private enum Bus { case music, effect }
    private var retiring: [UUID:(bus:Bus,player:AVAudioPlayer)] = [:]
    private var calibration = MixCalibration<SecureDigest>(nil)
    private var independentChannels=false
    private var scoreGain = 1.0, soundGain = 1.0, voiceGain = 1.0
    private var effectPreview = false
    private var libraryPlayback = false
    private var scoreFadeUntil = 0.0, soundFadeUntil = 0.0
    /// Owned by this score only. An interruption freezes the envelope,
    /// while an explicit pause remains held until the card resumes it.
    private struct CreditScore {
        var fade: CreditFade
        var level: Double
        let ceiling: Double
        var resumeOnActivation: Bool

        func snapshot(at now: TimeInterval) -> CreditFade {
            var copy = fade
            copy.pause(at: now)
            return copy
        }

        func apply(to player: AVAudioPlayer, at now: TimeInterval) {
            let point = snapshot(at: now)
            player.volume = Float(level * ceiling * point.fraction)
            if fade.running && point.remaining > 0 {
                player.setVolume(0, fadeDuration:point.remaining)
            }
        }
    }
    private var creditScore: CreditScore?

    func configureMix(_ mix: InitialMix?) {
        discardScoreVisit()
        stopAll()
        calibration = MixCalibration(mix)
        independentChannels=mix?.independentChannels == true
        scoreGain = calibration.master
        soundGain = calibration.master
        voiceGain = calibration.master
    }

    private func adjust(_ player: AVAudioPlayer?, target: Double, deadline: TimeInterval) {
        guard let player else { return }
        let remaining = deadline - ProcessInfo.processInfo.systemUptime
        if remaining > 0 && player.isPlaying { player.setVolume(Float(target),fadeDuration:remaining) }
        else { player.volume = Float(target) }
    }

    private func fade(_ old: AVAudioPlayer?, on bus: Bus, over duration: TimeInterval) {
        // Retarget the entire outgoing bus before raising the new player.
        // A rapid series of taps cannot leave several independent full-gain tails.
        for item in retiring.values where item.bus == bus {
            item.player.setVolume(0,fadeDuration:duration)
        }
        guard let old else { return }
        guard duration > 0, old.isPlaying, !paused else { old.stop(); return }
        if retiring.count >= 4, let quietest = retiring.min(by:{ $0.value.player.volume < $1.value.player.volume }) {
            retiring.removeValue(forKey:quietest.key)?.player.stop()
        }
        let key = UUID()
        retiring[key] = (bus,old)
        old.setVolume(0,fadeDuration:duration)
        queue.asyncAfter(deadline:.now()+duration+0.02) { [weak self] in
            self?.retiring.removeValue(forKey:key)?.player.stop()
        }
    }
    private func flushFades() {
        for clip in retiring.values { clip.player.stop() }
        retiring.removeAll(keepingCapacity:true)
    }
    private var sound: AVAudioPlayer?
    // Keep the short title click off the scene sound, score and speech buses.
    private var titleClick: AVAudioPlayer?
    private var titleClickGain = 1.0
    private var direct: AVAudioPlayer?
    // A player initialized from cached bytes has no URL. Keep the exact clip
    // that won language fallback, so a speed change never starts another take.
    private var directClip: MediaPaths.VoiceClip?
    private var activeVersion: VoiceWindow.Version?
    // Serial mixer queue. Only the terminal all-failed attempt can transfer
    // this one-shot evidence to the owner; activation retries lose eligibility.
    private var invalidRecording:(AudioTicket,[VoiceWindow.Version])?
    // Mixer queue only. A late error is a hint for the next manual request,
    // never permission to skip a file, generate speech or start a delayed replay.
    private var retryProbes:[VoiceWindow.Version]=[]

    func takeInvalidRecording(ticket:AudioTicket) -> [VoiceWindow.Version]? {
        guard let (owner,failed) = invalidRecording, owner === ticket else { return nil }
        invalidRecording=nil
        guard !paused, !ticket.cancelled, ticket.requestedLevel(or:1)>0 else { return nil }
        return failed
    }

    private static func invalidAudio(_ error:Error) -> Bool {
        var issue = error as NSError
        for _ in 0..<4 {
            switch issue.domain {
            case NSOSStatusErrorDomain:
                return [kAudioFileInvalidFileError,kAudioFileInvalidChunkError,
                        kAudioFileInvalidPacketOffsetError,kAudioFileUnsupportedFileTypeError]
                    .contains { Int($0) == issue.code }
            case NSCocoaErrorDomain:
                return issue.code == CocoaError.Code.fileReadCorruptFile.rawValue
            case AVFoundationErrorDomain:
                if issue.code == AVError.Code.fileFailedToParse.rawValue ||
                    issue.code == AVError.Code.fileFormatNotRecognized.rawValue { return true }
            default: return false
            }
            guard let next = issue.userInfo[NSUnderlyingErrorKey] as? NSError else { return false }
            issue = next
        }
        return false
    }

    private func retainDamage(_ attempts:[VoiceWindow.Version]?, ticket:AudioTicket) {
        guard let attempts, confirmedDamage(attempts,ticket:ticket) else { return }
        invalidRecording=(ticket,attempts)
    }

    // Both the final recovery and a new manual probe require independent evidence.
    private func confirmedDamage(_ attempts:[VoiceWindow.Version],ticket:AudioTicket) -> Bool {
        guard !attempts.isEmpty else { return false }
        for item in attempts {
            guard !paused, !ticket.cancelled, ticket.requestedLevel(or:1)>0,
                  VoiceWindow.Version(item.url,ceiling:item.size) == item else { return false }
            do {
                let file=try AVAudioFile(forReading:item.url)
                if file.length > 0 {
                    guard (1...2).contains(file.processingFormat.channelCount),
                          file.processingFormat.sampleRate.isFinite, file.processingFormat.sampleRate>0 else { return false }
                    let count=AVAudioFrameCount(min(1024,file.length))
                    guard let buffer=AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:count)
                    else { return false }
                    try file.read(into:buffer,frameCount:count)
                    guard buffer.frameLength == 0 else { return false }
                } else if file.length < 0 { return false }
            } catch {
                guard Self.invalidAudio(error) else { return false }
            }
            guard VoiceWindow.Version(item.url,ceiling:item.size) == item else { return false }
        }
        return !ticket.cancelled && !paused && ticket.requestedLevel(or:1)>0
    }

    private var pausedBytes: Data?
    private var pausedDirectTime: TimeInterval?
    private var observedVoiceTime: TimeInterval?
    private var pausedScoreTime: TimeInterval?
    private var rebuildProcessor = false
    private func matchesActiveSource(_ url:URL) -> Bool {
        guard let activeVersion else { return false }
        return VoiceWindow.Version(url,ceiling:activeVersion.size) == activeVersion
    }
    private struct Handoff {
        let outgoing: AVAudioPlayer
        var gain: Float
        var step = 0
    }
    private var handoff: Handoff?
    private var completion: AudioCompletion?
    private var directAttempt: UInt64=0
    private var directStartedAt: TimeInterval=0
    private var nextTake: ((Preferences) -> Void)?
    private var fallbackSettings: Preferences?
    private var currentChannel: Int?
    private var speed = 1.0
    private enum Transport: Sendable { case direct, processed, recovered }
    private var transport = Transport.direct
    private var usingProcessor: Bool { transport == .processed }
    // The pool can return the same node while its earlier completion is still queued.
    private var processorGeneration: UInt64 = 0
    private var processor: VoiceProcessor?

    private func retireProcessor() {
        guard let retired = processor else { return }
        processorGeneration &+= 1
        processor = nil
        processors.retire(retired)
    }

    private(set) var voiceActivationFailed = false
    private var currentSpeaker = ""
    private var paused = false
    private var resumeScore = false
    private var resumeSound = false
    private var resumeVoice = false
    private(set) var speaking = false

    // Pending generation does not own a player yet. Keep the latest volume,
    // pitch and rate on the same serial queue as the audio commands. A result
    // arriving in the background waits for resume, without blocking the queue.
    private struct PendingNarration {
        let ticket: AudioTicket
        var settings: Preferences
        let started: @Sendable (TimeInterval) -> Void
        let expired: @Sendable (AudioMixer, Preferences) -> Void
        var ready: (@Sendable (AudioMixer, Preferences) -> Void)?
        var parkedTooLate = false
        var skippedStream = false
        var clock: SpeechWaitClock
        var protection: DispatchWorkItem?
        var revision: UInt64 = 0

        mutating func suspendClock() {
            protection?.cancel()
            protection = nil
            revision &+= 1
            clock.pause(at:SpeechWaitClock.now)
        }
    }
    private var pendingNarration: PendingNarration?
    #if os(iOS) // LiveVoice
    private var liveOutput:LiveVoiceOutput?
    private var liveDelivery:(@Sendable (Double?,Double)->Void)?
    #endif
    private(set) var automaticallyReading = false

    /// SpeechWorkshop supports one explicit listener at a time. A panel
    /// asking for *another* synthesized take must not steal the tail of a
    /// live story stream. Files and cached clips bypass this handoff.
    func requestSynthesis(_ item:AudioTicket, start:@escaping @Sendable () -> Void) {
        guard !item.cancelled, pendingNarration?.ticket === item else { return }
        if let active=session.rendering, !active.cancelled, active !== item {
            session.waiting = (item,start)
            return
        }
        session.rendering=item
        start()
    }

    func endSynthesis(_ item:AudioTicket) {
        guard session.rendering === item else { return }
        session.rendering=nil
        guard let pending=session.waiting else { return }
        session.waiting=nil
        guard !pending.ticket.cancelled else { return }
        session.rendering=pending.ticket
        pending.start()
    }

    private func retireWaitingSynthesis(_ item:AudioTicket?) {
        if let item, session.waiting?.ticket === item { session.waiting=nil }
    }

    func setAutomaticReading(_ value:Bool) {
        guard value != automaticallyReading else { return }
        automaticallyReading = value
        pendingNarration?.clock.setAutomatic(value,at:SpeechWaitClock.now)
        protectNarration()
    }

    func reserveNarration(_ ticket:AudioTicket, settings:Preferences,
                          started:@escaping @Sendable (TimeInterval) -> Void,
                          expired:@escaping @Sendable (AudioMixer, Preferences) -> Void) {
        pendingNarration?.protection?.cancel()
        let clock = SpeechWaitClock(now:SpeechWaitClock.now,paused:paused,
                                    automatic:automaticallyReading)
        pendingNarration = PendingNarration(ticket:ticket,settings:settings,started:started,expired:expired,
                                            clock:clock)
        protectNarration()
    }

    /// Protect against a stalled Core ML operation. Only pending audio uses
    /// this clock. Never cut a playing take, or wait to fill unused time.
    private func protectNarration() {
        guard var request=pendingNarration, request.clock.activeSince != nil, !paused,
              request.ready == nil, !request.ticket.cancelled else { return }
        request.protection?.cancel()
        request.revision &+= 1
        let revision = request.revision
        let ticket = request.ticket
        let remaining = request.clock.remaining(at:SpeechWaitClock.now)
        let protection = DispatchWorkItem { [weak self,weak ticket] in
            guard let self, let ticket, !ticket.cancelled, !self.paused,
                  let pending=self.pendingNarration, pending.ticket === ticket,
                  pending.revision == revision, pending.ready == nil else { return }
            guard pending.clock.expired(at:SpeechWaitClock.now) else {
                self.protectNarration()
                return
            }
            self.retireWaitingSynthesis(ticket)
            self.pendingNarration = nil
            pending.expired(self,pending.settings)
        }
        request.protection = protection
        pendingNarration = request
        queue.asyncAfter(deadline:.now() + max(0.001,remaining), execute:protection)
    }

    func deliverNarration(_ ticket:AudioTicket, launch:@escaping @Sendable (AudioMixer, Preferences) -> Void) {
        #if os(iOS) // LiveVoice
        if self.ticket === ticket, let out=liveOutput {
            // Rendering ended without validation. Never replay the beginning
            // or advance on the strength of a truncated take.
            if !out.sealed { finished(ticket,failure:.decode) }
            return
        }
        #endif
        guard var request=pendingNarration, request.ticket === ticket, !ticket.cancelled else { return }
        if paused {
            pendingNarration?.parkedTooLate = request.clock.expired(at:SpeechWaitClock.now)
            pendingNarration?.ready=launch
        } else {
            request.protection?.cancel()
            pendingNarration=nil
            // A completed take parked during interruption was already delivered.
            if request.parkedTooLate || (request.ready == nil && request.clock.expired(at:SpeechWaitClock.now)) {
                request.expired(self,request.settings)
                return
            }
            launch(self,request.settings)
            if self.ticket === ticket, speaking, !ticket.cancelled {
                request.suspendClock()
                request.started(request.clock.elapsed(at:SpeechWaitClock.now))
            }
        }
    }

    private func activate() -> Bool {
        guard !sessionReady else { return true }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.ambient, mode: .default)
            try session.setActive(true)
            sessionReady = true
        } catch {
            sessionReady = false
        }
        return sessionReady
    }

    func checkSession() -> Bool {
        sessionReady = false
        return activate()
    }

    private var routeInspection: DispatchWorkItem?

    func routeChanged() {
        sessionReady = false
        routeInspection?.cancel()
        routeInspection = nil
        let samples=settingsAudition.routeCallbacks
        #if os(iOS) // VoiceTrial
        #if os(iOS) // LiveVoice
        let trial=trialOutput?.ticket ?? liveTrial?.token
        #else
        let trial=trialOutput?.ticket
        #endif
        #else
        let trial:AudioTicket?=nil
        #endif
        guard !paused, scoreExpected || speaking || samples.music != nil || samples.effect != nil || trial != nil else { return }
        let attempt = scoreAttempt
        let take = speaking ? ticket : nil
        // A route switch can stop a transport without sending either an
        // interruption or a completion. Let brief format changes settle,
        // then retire only the old stopped players. Never start a new route.
        let check = DispatchWorkItem { [weak self] in
            guard let self, !self.paused else { return }
            self.routeInspection = nil
            self.settingsAudition.settleAfterRoute(samples)
            #if os(iOS) // VoiceTrial
            #if os(iOS) // LiveVoice
            if let trial { self.restoreTrial(trial) }
            #endif
            if let trial, let active=self.trialOutput, active.ticket === trial,
               !trial.cancelled, !active.player.isPlaying {
                self.trialOutput=nil
                active.update(.failed(.playback))
            }
            #endif
            if self.scoreAttempt == attempt, self.scoreExpected, let player = self.score,
               !player.isPlaying, !self.settingsAudition.holds(player) {
                self.failScore()
            }
            guard let take, self.ticket === take, !take.cancelled, self.speaking else { return }
            #if os(iOS) // LiveVoice
            if self.liveOutput != nil { self.recoverFrames(take);return }
            #endif
            let running = self.usingProcessor ? self.processor?.running : self.direct?.isPlaying
            if running != true {
                self.sessionReady = false
                self.finished(take,failure:.interrupted)
            }
        }
        routeInspection = check
        queue.asyncAfter(deadline:.now() + .milliseconds(350),execute:check)
    }

    func discardOutput() {
        sessionReady = false
        // Pending asynchronous drains belong to the old pool. Replacing it
        // prevents them from returning invalid audio nodes to a new session.
        session.processors = VoiceProcessor.Pool()
    }

    func engineChanged(_ identity: ObjectIdentifier) {
        #if os(iOS) // LiveVoice
        if liveOutput?.identity == identity || liveTrial?.player.identity == identity { routeChanged();return }
        #endif
        guard let processor, processor.identity == identity, !processor.running, ticket != nil else { return }
        if paused {
            rebuildProcessor = true
            return
        }
        // iOS can publish this before the interruption or scene transition.
        // Give the owner the same bounded parking window as a route change.
        routeChanged()
    }

    func voicePosition(for item:AudioTicket) -> (seconds:Double, duration:Double, rate:Double)? {
        guard item === ticket, !item.cancelled, speaking, !paused, speed.isFinite, speed > 0 else { return nil }
        #if os(iOS) // LiveVoice
        if let out=liveOutput {
            guard let time=out.mediaTime else { return nil }
            return (time.0,time.1,speed)
        }
        #endif
        let time: (Double, Double)
        if usingProcessor {
            guard let cursor=processor?.mediaTime else { return nil }
            time=cursor
        } else {
            guard let direct, direct.isPlaying else { return nil }
            time=(direct.currentTime,direct.duration)
        }
        guard time.0.isFinite, time.0 >= 0, time.1.isFinite, time.1 > 0 else { return nil }
        observedVoiceTime=max(observedVoiceTime ?? 0,min(time.0,time.1))
        return (min(time.0,time.1),time.1,speed)
    }

    func volumes(_ value: Preferences) {
        #if os(iOS) // VoiceTrial
        if let trialOutput {
            trialOutput.player.volume=Float(trialOutput.ticket.requestedLevel(or:value.volume) * calibration.master)
        }
        #if os(iOS) // LiveVoice
        if let liveTrial {
            liveTrial.player.volume=Float(liveTrial.token.requestedLevel(or:value.volume) * calibration.master)
        }
        #endif
        #endif
        pendingNarration?.settings=value
        if var tail = creditScore, let score {
            let target = value.musicVolume * scoreGain
            if tail.level != target {
                tail.level = target
                creditScore = tail
                tail.apply(to: score, at: ProcessInfo.processInfo.systemUptime)
            }
        } else {
            adjust(score,target:value.musicVolume*scoreGain,deadline:scoreFadeUntil)
        }
        adjust(sound,target:value.effectVolume*soundGain,deadline:soundFadeUntil)
        titleClick?.volume = Float(value.effectVolume * titleClickGain)
        settingsAudition.volumes(music:value.musicVolume,effect:value.effectVolume)
        if nextTake != nil { fallbackSettings=value }
        let level = effectPreview ? value.effectVolume
            : value.effectiveVolume(currentSpeaker,channel:currentChannel,reference:libraryPlayback,
                                    independent:independentChannels)
        // The actor publishes the latest level before queueing this work.
        // A delayed drag step must not undo a subsequent mute or adjustment.
        let gain = Float((ticket?.requestedLevel(or:level) ?? level) * voiceGain)
        #if os(iOS) // LiveVoice
        if let out=liveOutput {
            out.volume=gain
            if speed != value.playbackRate {
                out.setRate(value.playbackRate)
                speed=value.playbackRate
            }
            return
        }
        #endif
        if var fade=handoff {
            let fraction=Float(fade.step)/4
            fade.gain=gain
            fade.outgoing.volume=gain*(1-fraction)
            processor?.volume=gain*fraction
            handoff=fade
        }
        else if usingProcessor { processor?.volume = gain }
        else { direct?.volume = gain }
        // Reference takes and the sound library follow their live gain only.
        guard speaking, !libraryPlayback, !effectPreview, let ticket,
              abs(value.playbackRate-speed)>0.001, !ticket.cancelled else { return }
        let nextRate = value.playbackRate
        let seconds: Double
        if let direct {
            if !paused, let left = moveToProcessor(direct, rate:nextRate, ticket:ticket, resuming:false) {
                seconds = left + 1
            } else {
                guard !ticket.cancelled else { return }
                seconds = max(0.01,direct.duration-direct.currentTime)/nextRate + 0.20
                direct.rate = Float(nextRate)
            }
        } else {
            if let time=voicePosition(for:ticket) {
                seconds=max(0.04,time.duration-time.seconds)/nextRate+1
            } else {
                let left = paused ? remaining : expires - ProcessInfo.processInfo.systemUptime
                seconds = max(0.04,left-1)*speed/nextRate+1
            }
            processor?.setRate(nextRate)
        }
        speed = nextRate
        if paused { remaining = seconds }
        else { startWatchdog(duration:seconds,ticket:ticket) }
    }

    private func endHandler(_ ticket:AudioTicket, from transport:Transport,
                            failure:AudioTicket.Failure? = nil) -> @Sendable () -> Void {
        let generation = processorGeneration
        return { [weak self] in
            self?.post { driver in
                // An earlier player may already have queued its final callback.
                // Direct, processed and interruption recovery each finish once.
                guard driver.transport == transport, driver.processorGeneration == generation else { return }
                // AVAudioPlayerNode can return the *unplayed* tail as the
                // route shuts down. A paused reader still owns that tail.
                if transport == .processed, driver.paused, driver.ticket === ticket {
                    driver.rebuildProcessor = true
                    return
                }
                driver.finished(ticket,failure:failure)
            }
        }
    }

    // A decode error may arrive after prepareToPlay and play both succeeded.
    // Consume the remaining candidates without ending the automatic-turn wait.
    // Queued callbacks from a discarded direct player share the speech ticket,
    // so also match the particular playback attempt.
    private func directHandler(_ ticket:AudioTicket,attempt:UInt64,failed:Bool) -> @Sendable () -> Void {
        { [weak self] in
            let reported=ProcessInfo.processInfo.systemUptime
            self?.post { mixer in
                guard mixer.ticket === ticket, !ticket.cancelled, mixer.transport == .direct,
                      mixer.directAttempt == attempt, let current=mixer.direct else { return }
                if failed, !mixer.paused,
                   current.currentTime==0, reported-mixer.directStartedAt <= min(0.20,current.duration/2),
                   let retry=mixer.nextTake, let settings=mixer.fallbackSettings {
                    retry(settings)
                } else {
                    if failed, !mixer.paused, !mixer.automaticallyReading, current.currentTime==0,
                       mixer.nextTake != nil, ticket.requestedLevel(or:1)>0,
                       let item=mixer.activeVersion {
                        mixer.retryProbes.removeAll { $0.url == item.url }
                        mixer.retryProbes.append(item)
                        if mixer.retryProbes.count>6 { mixer.retryProbes.removeFirst() }
                    }
                    mixer.finished(ticket,failure:failed ? .decode : nil)
                }
            }
        }
    }

    /// Only an uninterrupted, normal-speed take can migrate. On failure the
    /// current player keeps its position and applies the requested rate itself.
    private func moveToProcessor(_ player:AVAudioPlayer, rate:Double, ticket:AudioTicket,
                                 resuming:Bool) -> TimeInterval? {
        guard let clip = directClip, abs(rate-1) >= 0.001, !ticket.cancelled,
              matchesActiveSource(clip.url) else { return nil }
        directClip = nil // Do not rebuild a failed graph on every slider event.
        if processor == nil { processor = processors.take() }
        let gain = player.volume
        guard let processor, let duration = processor.play(file:clip.url,semitones:0,rate:rate,
              gain:resuming ? Double(gain) : 0,ticket:ticket,continuing:player,resuming:resuming,
               startGain:resuming ? { [scale=voiceGain] in ticket.resumeLevel(gain,scale:scale) ?? 0 } : nil,
               sameSource:{ self.matchesActiveSource(clip.url) },
               ended:endHandler(ticket,from:.processed)), processor.running else {
            retireProcessor()
            return nil
        }
        guard !ticket.cancelled else { retireProcessor(); return nil }
        player.delegate = nil
        completion = nil
        nextTake=nil
        fallbackSettings=nil
        direct = nil
        transport = .processed
        if resuming {
            player.stop()
        } else {
            handoff = Handoff(outgoing:player,gain:gain)
            fadeSpeech(ticket)
        }
        #if targetEnvironment(simulator)
        if processor.isMeasuring {
            let key = clip.language.rawValue+"-"+clip.url.deletingPathExtension().lastPathComponent
            measure(key,ticket:ticket,tries:9,warmed:false,processed:true)
        }
        #endif
        return duration
    }

    // A single short overlap, confined to the audio queue. Its two gains add
    // up to the current role gain, even if the user moves a volume slider.
    private func fadeSpeech(_ ticket:AudioTicket) {
        queue.asyncAfter(deadline:.now() + .milliseconds(4)) { [weak self] in
            guard let self, self.ticket === ticket, !ticket.cancelled, var fade = self.handoff else { return }
            fade.step += 1
            let fraction = Float(fade.step) / 4
            fade.outgoing.volume = fade.gain * (1-fraction)
            self.processor?.volume = fade.gain * fraction
            if fade.step == 4 {
                fade.outgoing.stop()
                self.handoff = nil
            } else {
                self.handoff = fade
                self.fadeSpeech(ticket)
            }
        }
    }

    func fadeCredits(_ tail: CreditFade, volume: Double) {
        guard let score else { return }
        let now = ProcessInfo.processInfo.systemUptime
        var current = tail
        current.pause(at: now)
        // The view and the audio queue can observe suspension in either
        // order. A delayed card callback must never restart a louder ramp.
        let limit = creditScore.map { $0.snapshot(at:now).fraction * $0.ceiling } ?? 1
        let ceiling = current.fraction > 0 ? min(1, limit/current.fraction) : 0
        if tail.running && !paused { _ = current.resume(at:now) }
        let state = CreditScore(fade:current, level:volume * scoreGain, ceiling:ceiling,
                                resumeOnActivation:paused && tail.running)
        scoreFadeUntil = 0
        creditScore = state
        state.apply(to:score, at:now)
    }

    // A menu can take over the music bus much later than the reader was
    // parked. Save the actual cursor at displacement, not at menu entry.
    // Keep only a file identity and a time; no second decoder stays open.
    func beginScoreVisit() {
        scoreVisit = true
        visitScore = score
        displacedScore = nil
    }

    func endScoreVisit() {
        scoreVisit = false
        visitScore = nil
    }

    func discardScoreVisit() {
        endScoreVisit()
        displacedScore = nil
    }

    private func clearScore() -> AVAudioPlayer? {
        let old = score
        if let old, old === visitScore, scoreExpected, let version=scoreVersion {
            let seconds=old.currentTime
            if seconds.isFinite, seconds >= 0, seconds < old.duration {
                displacedScore = ScorePosition(version:version, seconds:seconds)
            }
        }
        visitScore = nil
        scoreAttempt &+= 1
        #if targetEnvironment(simulator)
        if session.music === old { session.music = nil }
        #endif
        old?.delegate = nil
        scoreCompletion = nil
        score = nil
        scoreURL = nil
        scoreVersion = nil
        pausedScoreTime = nil
        scoreExpected = false
        scoreFadeUntil = 0
        creditScore = nil
        resumeScore = false
        return old
    }

    private func failScore() {
        visitScore = nil
        clearScore()?.stop()
        sessionReady = false
        scoreChanged?(false)
        scoreChanged = nil
    }

    @discardableResult
    private func startScore() -> Bool {
        guard let score, activate() else {
            failScore()
            return false
        }
        restoreTime(pausedScoreTime, on:score)
        pausedScoreTime=nil
        guard score.isPlaying || score.play() else {
            failScore()
            return false
        }
        scoreChanged?(true)
        return true
    }

    func playScore(_ url: URL?, volume: Double, restoring:Bool = false) {
        settingsAudition.replaceScore()
        let restore = restoring ? displacedScore : nil
        if restoring || !scoreVisit { displacedScore = nil }
        if restoring { visitScore = nil }
        if let url, url == scoreURL, score != nil, restore?.version.url != url {
            creditScore = nil
            adjust(score,target:volume*scoreGain,deadline:scoreFadeUntil)
            scoreExpected = true
            if restoring && scoreVisit { visitScore=score }
            if paused { resumeScore = true } else { startScore() }
            return
        }
        let outgoing = clearScore()
        guard let url else {
            fade(outgoing,on:.music,over:0.010)
            scoreChanged?(false)
            scoreChanged = nil
            return
        }
        let version=VoiceWindow.Version(url,ceiling:Int.max)
        guard (paused || activate()), let player = try? AVAudioPlayer(contentsOf:url),
              player.duration > 0, player.prepareToPlay() else {
            fade(outgoing,on:.music,over:0.010)
            failScore()
            return
        }
        scoreGain = calibration.gain(url,music:true)
        let target = Float(volume*scoreGain)
        player.numberOfLoops = -1
        if let restore, restore.version == version, restore.seconds < player.duration {
            player.currentTime=restore.seconds
        }
        player.volume = paused ? target : 0
        let attempt = scoreAttempt
        let callback = AudioCompletion { [weak self] in
            self?.post { driver in
                guard driver.scoreAttempt == attempt else { return }
                driver.failScore()
            }
        }
        scoreCompletion = callback
        player.delegate = callback
        score = player
        #if targetEnvironment(simulator)
        session.music = player
        #endif
        scoreURL = url
        scoreVersion = version
        if restoring && scoreVisit { visitScore=player }
        scoreExpected = true
        fade(outgoing,on:.music,over:0.010)
        if !paused {
            guard startScore() else { return }
            scoreFadeUntil = ProcessInfo.processInfo.systemUptime + 0.010
            player.setVolume(target,fadeDuration:0.010)
        } else { resumeScore = true }
    }

    func pauseMusic(_ value: Bool) {
        guard score != nil else { return }
        scoreExpected = !value
        if value { score?.pause(); resumeScore = false }
        else if paused { resumeScore = true }
        else if !settingsAudition.deferScore(score) { startScore() }
    }

    @discardableResult
    func audition(_ url:URL?,music:Bool,volume:Double,ticket:AudioTicket,
                  completed:@escaping @Sendable (_ failed:Bool)->Void) -> Bool {
        guard !ticket.cancelled else { return false }
        // A short effect may finish while a music sample remains active.
        // Only release the bus owned by this request and never revive a
        // borrowed score after a pause, stop, or newer request.
        let finish:@Sendable (Bool)->Void = { [weak self] failed in
            self?.post { driver in
                guard !ticket.cancelled else { return }
                if music {
                    if driver.settingsAudition.stopMusic(score:driver.score),driver.scoreExpected {
                        if driver.paused { driver.resumeScore=true } else { driver.startScore() }
                    }
                } else { driver.settingsAudition.stopEffect() }
                completed(failed)
            }
        }
        guard !paused,let url,volume>0,activate() else { finish(true); return false }
        let callback=AudioCompletion({ finish(false) },failed:{ finish(true) })
        let accepted=settingsAudition.play(url,music:music,volume:volume,
                                           gain:calibration.gain(url,music:music),score:score,
                                           ticket:ticket,callback:callback)
        guard !ticket.cancelled else { return false }
        if !accepted {
            sessionReady=false
            finish(true)
        }
        return accepted
    }

    func stopSettingsAuditions() {
        if settingsAudition.stop(score:score), scoreExpected {
            if paused { resumeScore=true } else { startScore() }
        }
    }

    func stopEffect(over duration: TimeInterval = 0.300) {
        fade(sound,on:.effect,over:duration)
        sound = nil
        resumeSound = false
    }

    func playTitleEffect(_ url: URL, volume: Double) {
        guard !paused, volume > 0, activate() else { return }
        if titleClick?.url != url {
            guard let player = try? AVAudioPlayer(contentsOf: url),
                  player.duration > 0, player.duration <= 0.5 else { return }
            titleClick?.stop()
            titleClickGain = calibration.gain(url, music:false)
            titleClick = player
        }
        guard let player = titleClick else { return }
        if player.isPlaying { player.stop() }
        player.currentTime = 0
        player.volume = Float(min(1,volume) * titleClickGain)
        if !player.play() { sessionReady = false }
    }

    func playEffect(_ url: URL?, volume: Double) {
        // Follow the script while muted. Raising the slider must reveal the
        // current cue at its actual position, never the previous one.
        guard !paused else { return }
        guard let url else { stopEffect(over:0.006); return }
        guard activate(), let player = try? AVAudioPlayer(contentsOf:url),
              player.prepareToPlay() else {
            stopEffect(over:0.006)
            return
        }
        soundGain = calibration.gain(url,music:false)
        player.volume = 0
        fade(sound,on:.effect,over:0.050)
        sound = player
        guard player.play() else {
            sessionReady = false
            sound = nil
            return
        }
        soundFadeUntil = ProcessInfo.processInfo.systemUptime + 0.050
        player.setVolume(Float(volume*soundGain),fadeDuration:0.050)
    }

    func speak(_ clips: [MediaPaths.VoiceClip], speaker: String, preference: VoiceLanguage,
               settings: Preferences, channel:Int?, originalPitch: Bool, ticket: AudioTicket,
               library:Bool, effectPreview:Bool, librarySource:ListeningClip.Source = .effect,
               rejected:[VoiceWindow.Version]?=nil,
               update:(@Sendable (AudioRack.Playback?) -> Void)?=nil,
               ended: @escaping @Sendable () -> Void) -> AudioRack.Playback? {
        stopVoice()
        voiceActivationFailed = false
        currentSpeaker = speaker
        currentChannel = channel
        speed = library ? 1 : settings.playbackRate
        let volume = effectPreview ? settings.effectVolume
            : settings.effectiveVolume(speaker,channel:channel,reference:library,independent:independentChannels)
        guard !paused, volume > 0, !clips.isEmpty, !ticket.cancelled else { return nil }
        self.effectPreview = effectPreview
        libraryPlayback = library
        invalidRecording=nil
        let reusedActivation = sessionReady
        guard activate() else {
            voiceActivationFailed = true
            return nil
        }
        self.ticket = ticket
        onEnd = ended
        var failures=rejected
        func refused(_ version:VoiceWindow.Version?) {
            guard let version else { failures=nil; return }
            failures?.append(version)
        }
        for (position,clip) in clips.enumerated() {
            guard !ticket.cancelled else { break }
            if clip.language != preference, let failed=failures, !failed.isEmpty {
                // Only independently confirmed target-language damage may
                // divert a replay to a single, owner-authorized render. If
                // confirmation fails keep the original same-line fallback.
                retainDamage(failed,ticket:ticket)
                if invalidRecording != nil { break }
                failures=nil
            }
            let localRender = ticket.generated.holds(clip.url)
            voiceGain = library && librarySource == .effect
                ? calibration.gain(clip.url,music:false) : calibration.master
            activeVersion=VoiceWindow.Version(clip.url,ceiling:Int.max)
            let factor = voiceGain
            func startGain() -> Float { Float(ticket.requestedLevel(or:volume) * factor) }
            let shift = originalPitch ? 0 : settings.pitch(for: speaker, language: clip.language)
            // Change rate and pitch independently. Keep music and effects
            // outside the speech processor, including during automatic play.
            let needsProcessor = !effectPreview && (abs(shift) >= 0.01 || abs(speed - 1) >= 0.001)
            if needsProcessor {
                if processor == nil { processor = processors.take() }
                if let duration = processor?.play(file:clip.url,semitones:shift,rate:speed,
                                                   gain:volume * factor,ticket:ticket,startGain:startGain,
                                                   ended:endHandler(ticket,from:.processed)),
                   processor?.running == true {
                    guard !ticket.cancelled else { break }
                    transport = .processed
                    speaking = true
                    startWatchdog(duration:duration+1,ticket:ticket)
                    #if targetEnvironment(simulator)
                    if processor?.isMeasuring == true {
                        let file = clip.language.rawValue+"-"+clip.url.deletingPathExtension().lastPathComponent
                        measure(file, ticket:ticket, tries:9, warmed:false,processed:true)
                    }
                    #endif
                    if localRender { ticket.notePrediction(.selected) }
                    return AudioRack.Playback(language:clip.language,requested:preference,semitones:shift,
                                              duration:duration,mediaDuration:duration*speed,usedPitchUnit:true,
                                              isAI:localRender)
                }
                // A cancelled schedule can still own a buffer. Detach it before
                // falling back to the direct player or opening another file.
                retireProcessor()
            }
            guard !ticket.cancelled else { break }
            if !automaticallyReading, !library, !effectPreview, position+1<clips.count || failures != nil,
               let item=activeVersion, retryProbes.contains(item) {
                // Recheck under this ticket. Only the final all-failed path
                // may deliver evidence for a replacement voice to the owner.
                if confirmedDamage([item],ticket:ticket) {
                    refused(item)
                    continue
                }
                retryProbes.removeAll { $0 == item }
            }
            let cached = localRender ? nil :
                window.take(clip.url).flatMap { try? AVAudioPlayer(data:$0) }
            guard let player = cached ?? (try? AVAudioPlayer(contentsOf:clip.url)) else {
                refused(activeVersion)
                continue
            }
            directAttempt &+= 1
            let callback = AudioCompletion(directHandler(ticket,attempt:directAttempt,failed:false),
                                           failed:directHandler(ticket,attempt:directAttempt,failed:true))
            player.delegate = callback
            player.enableRate = true
            player.rate = Float(speed)
            #if targetEnvironment(simulator)
            player.isMeteringEnabled = ProcessInfo.processInfo.arguments.contains("-VoiceProof")
            #endif
            guard player.prepareToPlay(), !ticket.cancelled, player.duration.isFinite, player.duration > 0 else {
                refused(activeVersion)
                continue
            }
            directStartedAt=ProcessInfo.processInfo.systemUptime
            player.volume = startGain()
            if !player.play() {
                // A prepared player can reject the first Play after an
                // unannounced deactivation. Retry the original graph once.
                // Clearing the cached activation bounds this to one retry.
                failures=nil
                guard reusedActivation, !ticket.cancelled else { continue }
                player.delegate = nil
                sessionReady = false
                return speak(Array(clips.dropFirst(position)), speaker:speaker, preference:preference,
                             settings:settings, channel:channel, originalPitch:originalPitch, ticket:ticket,
                             library:library, effectPreview:effectPreview, librarySource:librarySource,
                             update:update, ended:ended)
            }
            direct = player
            if !library, !effectPreview, position+1<clips.count || failures != nil {
                let remainingClips=Array(clips.dropFirst(position+1))
                refused(activeVersion)
                let earlier=failures
                fallbackSettings=settings
                nextTake={ [weak self] latest in
                    guard let self, !ticket.cancelled else { return }
                    if remainingClips.isEmpty {
                        // Only directHandler's zero-progress, early decode path reaches here.
                        self.retainDamage(earlier,ticket:ticket)
                        guard self.invalidRecording != nil, let update else {
                            self.finished(ticket,failure:.decode)
                            return
                        }
                        self.stopVoice()
                        update(nil)
                        return
                    }
                    let fallback=self.speak(remainingClips,speaker:speaker,preference:preference,settings:latest,
                        channel:channel,originalPitch:originalPitch,ticket:ticket,library:false,
                        effectPreview:false,librarySource:librarySource,rejected:earlier,update:update,ended:ended)
                    if !ticket.cancelled {
                        update?(fallback)
                        // update owns final delivery, including any permitted same-ticket retry.
                        if fallback==nil && update==nil { ended() }
                    }
                }
            }
            if !library && !effectPreview && !needsProcessor { directClip = clip }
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
            if localRender { ticket.notePrediction(.selected) }
            return AudioRack.Playback(language:clip.language,requested:preference,semitones:0,
                                      duration:length,mediaDuration:player.duration,usedPitchUnit:false,
                                      pitchFallback:abs(shift) >= 0.01,isAI:localRender)
        }
        if invalidRecording == nil { retainDamage(failures,ticket:ticket) }
        if invalidRecording == nil, !library, !effectPreview, !ticket.cancelled,
           ticket.requestedLevel(or:volume)>0 {
            ticket.record(.unplayable)
        }
        // If every backend refused playback the session may have lost activation
        // without a notification. Recheck on the next request, never on cancellation.
        if !ticket.cancelled { sessionReady=false }
        stopVoice()
        return nil
    }

    #if targetEnvironment(simulator)
    private func measure(_ key:String,ticket:AudioTicket,tries:Int,warmed:Bool,processed:Bool = false) {
        // A decode retry keeps the ticket. Never label its replacement
        // player's meter reading with the earlier take's name or cache state.
        let attempt = directAttempt
        let generation = processorGeneration
        queue.asyncAfter(deadline:.now()+0.16) { [weak self] in
            guard let self, self.ticket === ticket, !ticket.cancelled,
                  (processed ? self.processorGeneration == generation : self.directAttempt == attempt),
                  self.transport == (processed ? .processed : .direct) else { return }
            let reading: (rate:Float,level:Float,time:Double)?
            if self.usingProcessor {
                reading = self.processor?.reading
            } else if let player = self.direct, player.isPlaying {
                player.updateMeters()
                reading = (player.rate,player.averagePower(forChannel:0),player.currentTime)
            } else {
                reading = nil
            }
            if let reading, reading.level > -65, reading.time > 0 {
                let rate = Int((reading.rate*100).rounded())
                let music = self.session.music?.isPlaying == true
                let path = self.usingProcessor ? "pitch" : (warmed ? "cached" : "file")
                let offset = processed && self.processor?.resumedSegment == true ? ":resumed" : ""
                let data = "\(key)@\(rate):\(music ? "music":"solo"):\(path)" + offset
                print("SPEECH-CHECK \(data) level \(reading.level) time \(reading.time)")
                Task { @MainActor in
                    if !ticket.cancelled { InterfaceDemo.recordSpeechProof(data) }
                }
            } else if tries > 0 {
                self.measure(key,ticket:ticket,tries:tries-1,warmed:warmed,processed:processed)
            }
        }
    }
    #endif
    // The delegate remains authoritative. At an estimated deadline, grant
    // additional time only while source frames are actually advancing.
    /// Keep the full deadline for pause/recovery, but detect a stopped
    /// transport long before a long-form take would otherwise have ended.
    /// A missing preroll timestamp alone is not evidence of a stalled graph.
    private func startWatchdog(duration: TimeInterval, ticket: AudioTicket, observed: Double? = nil) {
        watchdog?.cancel()
        let seconds = duration.clamped(to: 0.04 ... 3600)
        remaining = seconds
        expires = ProcessInfo.processInfo.systemUptime + seconds
        let job = DispatchWorkItem { [weak self] in
            guard let self, self.ticket === ticket, !ticket.cancelled, !self.paused else { return }
            let until = self.expires - ProcessInfo.processInfo.systemUptime
            if let time=self.voicePosition(for:ticket) {
                // Let the processor drain its last buffer and deliver its
                // own completion even when the source clock has reached EOF.
                if time.seconds >= time.duration {
                    if until > 0.01 { self.startWatchdog(duration:until,ticket:ticket) }
                    else { self.finished(ticket) }
                    return
                }
                if let observed, time.seconds <= observed + 0.001 {
                    self.finished(ticket,failure:.stalled)
                    return
                }
                let left=(time.duration-time.seconds)/time.rate
                let tail=self.usingProcessor ? 1.0 : 0.2
                self.startWatchdog(duration:max(0.15,left+tail),ticket:ticket,observed:time.seconds)
                return
            }
            let running = self.usingProcessor ? self.processor?.running : self.direct?.isPlaying
            if running == true, until > 0.01 {
                self.startWatchdog(duration:until,ticket:ticket,observed:observed)
            } else {
                self.finished(ticket,failure:.interrupted)
            }
        }
        watchdog = job
        queue.asyncAfter(deadline: .now() + min(seconds,1.5), execute: job)
    }

    private func finished(_ item: AudioTicket, failure:AudioTicket.Failure? = nil) {
        guard ticket === item, !item.cancelled else { return }
        if let failure { item.record(failure) }
        let notify = onEnd
        #if os(iOS) // LiveVoice
        if failure != nil { liveDelivery?(nil,speed) }
        #endif
        stopVoice()
        notify?()
    }

    func stopVoice() {
        let leased = ticket?.generated
        defer { withExtendedLifetime(leased) {} }
        ticket = nil
        #if os(iOS) // LiveVoice
        liveDelivery=nil
        liveOutput?.stop()
        liveOutput=nil
        #endif
        pendingNarration?.protection?.cancel()
        retireWaitingSynthesis(pendingNarration?.ticket)
        pendingNarration = nil
        onEnd = nil
        remaining = 0
        resumeVoice = false
        speaking = false
        watchdog?.cancel()
        watchdog = nil
        handoff?.outgoing.stop()
        handoff = nil
        directClip = nil
        activeVersion=nil
        pausedBytes=nil
        pausedDirectTime=nil
        observedVoiceTime=nil
        rebuildProcessor=false
        nextTake=nil
        fallbackSettings=nil
        retireProcessor()
        direct?.delegate = nil
        direct?.stop()
        direct = nil
        completion = nil
        transport = .direct
    }

    private func pausedTime(_ player: AVAudioPlayer?) -> TimeInterval? {
        guard let player else { return nil }
        let t=player.currentTime
        return t.isFinite && t >= 0 && t < player.duration ? t : nil
    }

    private func restoreTime(_ seconds:TimeInterval?, on player:AVAudioPlayer) {
        guard let seconds, !player.isPlaying, seconds >= 0, seconds < player.duration else { return }
        // Leave the decoder alone on the ordinary pause path. Some system
        // interruptions reset its cursor after pause() has returned.
        let current=player.currentTime
        if !current.isFinite || abs(current-seconds)>0.005 { player.currentTime=seconds }
    }

    func pause(keepingSession:Bool = false) {
        if !keepingSession {
            sessionReady = false
            // This includes a phone call while an in-game menu is open.
            if speaking && usingProcessor { rebuildProcessor=true }
        }
        guard !paused else { return }
        routeInspection?.cancel()
        routeInspection = nil
        let point=ticket.flatMap { voicePosition(for:$0) }
        pendingNarration?.suspendClock()
        paused = true
        // A click that was interrupted must never restart with the scene.
        titleClick?.stop()
        flushFades()
        if let handoff {
            handoff.outgoing.stop()
            processor?.volume = handoff.gain
            self.handoff = nil
        }
        settingsAudition.stop(score:score)
        // AVAudioSession may have paused the player before notifying us.
        // Remember explicit playback intent without waking a manually paused song.
        resumeScore = scoreExpected && score != nil
        if var tail = creditScore, tail.fade.running, let score {
            let now = ProcessInfo.processInfo.systemUptime
            tail.fade.pause(at:now)
            tail.resumeOnActivation = tail.fade.remaining > 0
            creditScore = tail
            tail.apply(to:score, at:now)
        }
        resumeSound = sound?.isPlaying == true
        resumeVoice = speaking
        if speaking {
            if let point {
                remaining=max(0.04,(point.duration-point.seconds)/point.rate)+(usingProcessor ? 1 : 0.2)
            } else {
                remaining=max(0.04,expires - ProcessInfo.processInfo.systemUptime)
            }
            watchdog?.cancel()
            watchdog = nil
        }
        score?.pause()
        pausedScoreTime=pausedTime(score)
        sound?.pause()
        #if os(iOS) // LiveVoice
        liveOutput?.pause()
        #endif
        processor?.pause(minimum:observedVoiceTime)
        direct?.pause()
        if let direct {
            pausedDirectTime=max(observedVoiceTime ?? 0,pausedTime(direct) ?? 0)
        }
        if usingProcessor, let activeVersion, let ticket, !ticket.cancelled {
            // File-backed renders stay pinned until their transport retires.
            pausedBytes = ticket.generated.holds(activeVersion.url) ? nil : window.retainedTake(activeVersion)
        }
    }

    /// A route interruption can invalidate the audio engine. Salvage the same
    /// take at its paused position without replaying the start or another dub.
    private func recoverVoice(_ ticket:AudioTicket) -> Bool {
        guard !ticket.cancelled, let processor,
              let point = processor.checkpoint(remaining:max(0,remaining-1)*speed) else { return false }
        let gain = processor.volume
        let pitch = processor.semitones
        retireProcessor()
        if rebuildProcessor, !ticket.cancelled, matchesActiveSource(point.url),
           let replacement=processors.take() {
            self.processor=replacement
            // Only a reset device requires a new segment. The original player
            // is already silent and its completion no longer owns this ticket.
            if let seconds=replacement.play(file:point.url,semitones:pitch,rate:speed,
                    gain:Double(gain),ticket:ticket,checkpoint:point.offset,
                    startGain:{ [scale=voiceGain] in ticket.resumeLevel(gain,scale:scale) ?? 0 },
                    sameSource:{ self.matchesActiveSource(point.url) },
                    ended:endHandler(ticket,from:.processed)), replacement.running, !ticket.cancelled {
                remaining=seconds+1
                return true
            }
            retireProcessor()
        }
        guard !ticket.cancelled else { return false }
        let backup=pausedBytes.flatMap { try? AVAudioPlayer(data:$0) }
        guard let player=backup ?? (matchesActiveSource(point.url) ? try? AVAudioPlayer(contentsOf:point.url) : nil),
              abs(player.duration-point.length) <= 0.05,
              player.duration > point.offset else { return false }
        let callback = AudioCompletion(endHandler(ticket,from:.recovered),
                                       failed:endHandler(ticket,from:.recovered,failure:.decode))
        player.delegate = callback
        player.enableRate = true
        player.rate = Float(speed)
        guard player.prepareToPlay(), !ticket.cancelled,
              backup != nil || matchesActiveSource(point.url),
              let current=ticket.resumeLevel(gain,scale:voiceGain) else { return false }
        player.currentTime = point.offset
        player.volume=current
        guard !ticket.cancelled, player.play() else { return false }
        direct = player
        completion = callback
        transport = .recovered
        remaining = (player.duration-point.offset)/speed+0.2
        return true
    }

    // Report only a change of transport for the same live take. A successful
    // recovery is neither a second preparation nor a completion.
    func resume() -> AudioTicket? {
        guard paused else { return nil }
        var restored: AudioTicket?
        paused = false
        if pendingNarration != nil {
            pendingNarration?.clock.resume(at:SpeechWaitClock.now)
            protectNarration()
        }
        defer {
            if let request=pendingNarration, let launch=request.ready {
                deliverNarration(request.ticket,launch:launch)
            }
        }
        if (resumeScore || resumeSound || resumeVoice) && !activate() {
            if resumeScore { failScore() }
            if let ticket { finished(ticket,failure:.interrupted) }
            resumeSound = false
            resumeVoice = false
            return nil
        }
        if resumeScore, startScore(), var tail=creditScore, tail.resumeOnActivation, let score {
            let now = ProcessInfo.processInfo.systemUptime
            _ = tail.fade.resume(at:now)
            tail.resumeOnActivation = false
            creditScore = tail
            tail.apply(to:score, at:now)
        }
        if resumeSound { sound?.play() }
        if resumeVoice, speaking, let ticket, !ticket.cancelled {
            defer { pausedBytes=nil; pausedDirectTime=nil; rebuildProcessor=false }
            #if os(iOS) // LiveVoice
            if let out=liveOutput {
                resumeVoice=false
                if !out.resume() { finished(ticket,failure:.interrupted) }
                return nil
            }
            #endif
            let started:Bool
            if usingProcessor {
                if rebuildProcessor && processor?.atEnd == true { finished(ticket); return nil }
                if !rebuildProcessor,
                   processor?.resume(startGain:{ ticket.resumeLevel($0,scale:voiceGain) }) == true { started = true }
                else {
                    started = recoverVoice(ticket)
                    if started && !usingProcessor { restored = ticket }
                }
            } else if let direct {
                if let t=pausedDirectTime, t >= direct.duration { finished(ticket); return nil }
                restoreTime(pausedDirectTime,on:direct)
                if let left = moveToProcessor(direct,rate:speed,ticket:ticket,resuming:true) {
                    remaining = left + 1
                    started = true
                } else {
                    if let current=ticket.resumeLevel(direct.volume,scale:voiceGain) { direct.volume=current }
                    started = !ticket.cancelled && direct.play()
                }
            } else { started = false }
            if !started { finished(ticket,failure:.interrupted) }
            else if !ticket.cancelled { startWatchdog(duration:remaining, ticket:ticket) }
        }
        resumeVoice = false
        resumeSound = false
        resumeScore = false
        return restored
    }

    func stopAll() {
        routeInspection?.cancel()
        routeInspection = nil
        stopVoice()
        flushFades()
        titleClick?.stop()
        titleClick = nil
        settingsAudition.stop()
        clearScore()?.stop()
        scoreChanged = nil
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

#if targetEnvironment(simulator)
/// One probe per synthetic test take. Sample only the speech mix, downstream
/// of the time-pitch unit. The separate music player cannot trigger a pass.
private final class PitchProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var peak: Float = -160
    var level: Float {
        lock.lock()
        defer { lock.unlock() }
        return peak
    }
    func observe(_ buffer: AVAudioPCMBuffer) {
        guard let samples = buffer.floatChannelData?.pointee, buffer.frameLength > 0 else { return }
        let count = Int(buffer.frameLength), step = Int(buffer.stride)
        var energy: Float = 0
        for i in 0..<count {
            let sample = samples[i * step]
            energy += sample * sample
        }
        guard energy.isFinite && energy > 0 else { return }
        let db = 10 * log10(energy / Float(count))
        lock.lock()
        peak = max(peak,db)
        lock.unlock()
    }
}
#endif

/// Speech has its own signal path. Sound effects and background loops never enter the time-pitch unit.
private final class VoiceProcessor {
    /// Only the mixer checks out nodes. Once the graph is silent, the last
    /// file and its scheduled buffers belong to a worker until stop returns.
    /// A slow drain must not serialize the next history replay behind it.
    final class Pool: @unchecked Sendable {
        private struct Transfer: @unchecked Sendable {
            let processor: VoiceProcessor
        }
        private let lock = NSLock()
        private var idle: VoiceProcessor?
        private var pending = 0
        private static let limit = 3

        func take() -> VoiceProcessor? {
            lock.lock()
            let available = idle
            idle = nil
            let canCreate = pending < Self.limit
            lock.unlock()
            // Do not hold the lock during any AVFoundation operation.
            if let available { return available }
            return canCreate ? VoiceProcessor() : nil
        }

        func retire(_ processor: VoiceProcessor) {
            guard processor.silence() else { return }
            let move = Transfer(processor:processor)
            lock.lock()
            pending += 1
            lock.unlock()
            DispatchQueue.global(qos:.utility).async { [self,move] in
                move.processor.flush()
                lock.lock()
                pending -= 1
                if idle == nil { idle = move.processor }
                lock.unlock()
            }
        }
    }

    private let engine = AVAudioEngine()
    private let source = AVAudioPlayerNode()
    var identity: ObjectIdentifier { ObjectIdentifier(engine) }
    var running: Bool { engine.isRunning && source.isPlaying }
    private let tuner = AVAudioUnitTimePitch()
    var semitones: Double { Double(tuner.pitch) / 100 }
    private var configuredFormat: AVAudioFormat?
    private var currentFile: AVAudioFile?
    private var scheduledPCM: AVAudioPCMBuffer?
    private var startFrame: Int64 = 0
    private var pausedPosition: Double?
    /// A resumed segment and a live speed change can both start halfway
    /// through the same file. Player timestamps start at the segment origin.
    var mediaTime: (Double, Double)? {
        guard running, let file=currentFile,
              let render=source.lastRenderTime, let stamp=source.playerTime(forNodeTime:render),
              stamp.sampleTime >= 0, stamp.sampleRate.isFinite, stamp.sampleRate > 0 else { return nil }
        let hz=file.processingFormat.sampleRate
        return (Double(startFrame)/hz + Double(stamp.sampleTime)/stamp.sampleRate, Double(file.length)/hz)
    }

    #if targetEnvironment(simulator)
    private var probe: PitchProbe?
    var resumedSegment: Bool { startFrame > 0 }
    var usesPCM: Bool { scheduledPCM != nil }
    var isMeasuring: Bool { probe != nil }
    var reading: (rate:Float,level:Float,time:Double)? {
        guard let probe, source.isPlaying, !tuner.bypass,
              let render = source.lastRenderTime, let stamp = source.playerTime(forNodeTime:render),
              stamp.sampleRate > 0 else { return nil }
        return (tuner.rate,probe.level,Double(stamp.sampleTime)/stamp.sampleRate)
    }
    #endif
    var volume: Float {
        get { source.volume }
        set { source.volume = newValue }
    }

    init() {
        engine.attach(source)
        engine.attach(tuner)
    }

    func setRate(_ rate:Double) { tuner.rate = Float(rate) }

    /// Decode bounded speech on the mixer queue. Cancelling a scheduled
    /// compressed segment can leave the next history take waiting in stop().
    /// Long recordings keep the streaming path. No second PCM copy is held.
    private static func shortTake(_ file: AVAudioFile) throws -> AVAudioPCMBuffer? {
        let format = file.processingFormat
        let channels = Int(format.channelCount)
        guard (1...2).contains(channels), !format.isInterleaved, format.commonFormat == .pcmFormatFloat32,
              file.length > 0, file.length <= (8 << 20) / (channels * MemoryLayout<Float>.stride),
              let frames = AVAudioFrameCount(exactly:file.length),
              let buffer = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:frames) else { return nil }
        // A failed read must fall through to the direct player and next takes,
        // not requeue the unreadable source on a node with no decode-error signal.
        try file.read(into:buffer,frameCount:frames)
        guard buffer.frameLength > 0 else { throw CocoaError(.fileReadCorruptFile) }
        guard buffer.frameLength == frames, buffer.floatChannelData != nil else {
            file.framePosition=0
            return nil
        }
        return buffer
    }

    func play(file url: URL, semitones: Double, rate:Double, gain: Double, ticket: AudioTicket,
              continuing previous:AVAudioPlayer? = nil, resuming:Bool = false,
              checkpoint:TimeInterval? = nil,
              startGain:(() -> Float)? = nil,
              sameSource:() -> Bool = { true },
              ended: @escaping @Sendable () -> Void) -> TimeInterval? {
        do {
            let file = try AVAudioFile(forReading: url)
            let format = file.processingFormat
            guard (1 ... 2).contains(Int(format.channelCount)), format.sampleRate.isFinite,
                  format.sampleRate > 0, file.length > 0,
                  engine.outputNode.outputFormat(forBus: 0).channelCount > 0 else { return nil }
            guard !ticket.cancelled else { return nil }
            let pcm = try Self.shortTake(file)
            guard !ticket.cancelled, sameSource() else { return nil }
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
            guard !ticket.cancelled, engine.isRunning else { engine.pause(); return nil }
            // Opening the file and attaching the graph may take time. Sample
            // the old clock only now, while its original audio is still live.
            var segment: (start:Int64,count:UInt32)?
            if let position = checkpoint ?? previous?.currentTime {
                let length = Double(file.length) / format.sampleRate
                let previousLength=previous?.duration ?? length
                guard (checkpoint != nil || resuming || previous?.isPlaying == true),
                      position.isFinite, position >= 0,
                      abs(previousLength-length) <= max(0.05,2048/format.sampleRate),
                      min(previousLength,length)-position > (checkpoint == nil ? 0.04 : 0),
                      let start = Int64(exactly:(position * format.sampleRate).rounded(.down)),
                      start >= 0, start < file.length,
                      let count = UInt32(exactly:file.length-start) else {
                    engine.pause()
                    return nil
                }
                segment = (start,count)
            }
            currentFile = file
            startFrame = segment?.start ?? 0
            pausedPosition = nil
            #if targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("-VoiceProof") {
                let meter = PitchProbe()
                probe = meter
                engine.mainMixerNode.installTap(onBus:0,bufferSize:1024,format:nil) { buffer,_ in
                    meter.observe(buffer)
                }
            }
            #endif
            if let pcm, let planes = pcm.floatChannelData {
                // Read the outgoing clock after decode and graph setup. Trim
                // in place so the transfer never repeats the previous onset.
                if let segment {
                    let bytes = Int(segment.count) * MemoryLayout<Float>.stride
                    for channel in 0..<Int(format.channelCount) {
                        let plane = planes[channel]
                        memmove(plane,plane.advanced(by:Int(segment.start)),bytes)
                    }
                    pcm.frameLength = segment.count
                }
                scheduledPCM = pcm
                source.scheduleBuffer(pcm, completionCallbackType:.dataPlayedBack) { _ in ended() }
            } else if let segment {
                source.scheduleSegment(file,startingFrame:segment.start,frameCount:segment.count,at:nil,
                                       completionCallbackType:.dataPlayedBack) { _ in ended() }
            } else {
                source.scheduleFile(file, at:nil,completionCallbackType:.dataPlayedBack) { _ in ended() }
            }
            // The mixer retires the graph on every failed start. Even before
            // play(), stopping a scheduled node can block the calling queue.
            guard !ticket.cancelled else { return nil }
            // Initial play can span disk access or a route restart. A transfer
            // from an audible player instead keeps its existing zero-gain ramp.
            if let startGain { source.volume=startGain() }
            source.play()
            return Double(file.length - startFrame) / format.sampleRate / rate
        } catch {
            return nil
        }
    }

    private func silence() -> Bool {
        guard currentFile != nil else { return false }
        // Stop rendering this voice before flushing scheduled player events.
        // The output tap belongs to this take only. Completion callbacks
        // enqueue work on the mixer and never perform teardown themselves.
        engine.pause()
        #if targetEnvironment(simulator)
        if probe != nil {
            engine.mainMixerNode.removeTap(onBus:0)
            probe = nil
        }
        #endif
        return true
    }

    private func flush() {
        source.stop()
        scheduledPCM = nil
        currentFile = nil
        pausedPosition = nil
    }

    func pause(minimum:TimeInterval? = nil) {
        guard let file = currentFile else { return }
        pausedPosition = minimum
        if let render = source.lastRenderTime, let stamp = source.playerTime(forNodeTime:render),
           stamp.sampleRate.isFinite, stamp.sampleRate > 0, stamp.sampleTime > 0 {
            let offset = Double(startFrame) / file.processingFormat.sampleRate +
                         Double(stamp.sampleTime) / stamp.sampleRate
            pausedPosition=max(minimum ?? 0,offset)
        }
        source.pause()
        engine.pause()
    }

    var atEnd: Bool {
        guard let file=currentFile, let pausedPosition else { return false }
        return pausedPosition >= Double(file.length)/file.processingFormat.sampleRate
    }

    func checkpoint(remaining:TimeInterval) -> (url:URL,offset:Double,length:Double)? {
        guard let file = currentFile else { return nil }
        let rate = file.processingFormat.sampleRate
        let length = Double(file.length) / rate
        let offset = pausedPosition ?? max(Double(startFrame)/rate,length-remaining)
        guard offset.isFinite, offset >= 0, offset < length else { return nil }
        return (file.url,offset,length)
    }

    func resume(startGain:(Float) -> Float? = { $0 }) -> Bool {
        guard currentFile != nil else { return false }
        do {
            try engine.start()
            guard engine.isRunning, let gain=startGain(source.volume) else { return false }
            source.volume=gain
            source.play()
            return source.isPlaying
        } catch {
            return false
        }
    }
}

#if os(iOS) // VoiceTrial
extension AudioRack {
    private struct TrialRequest {
        let ticket: AudioTicket
        let start: TimeInterval
        let update: @MainActor @Sendable (VoiceTrialState) -> Void
        var volume: Double
        var received = false
        let watch: TrialWatch
        var phase=VoiceTrialState.queued
    }

    /// This is an independent render, never a candidate of a story cue.
    /// The original, imported and preloaded takes remain outside this path.
    func startVoiceTrial(paths:MediaPaths, settings:Preferences, trace:TrialTrace,
                         update:@escaping @MainActor @Sendable (VoiceTrialState)->Void) {
        stopVoice()
        stopSettingsAuditions()
        trialTiming=nil
        trialStreamed=false
        guard settings.volume>0 else { update(.failed(.muted)); return }
        let next=AudioTicket(), driver=mixer
        let start=trace.requestedAt
        let watch=TrialWatch(start:start, memory:trace.memory)
        trialRequest=TrialRequest(ticket:next,start:start,update:update,volume:settings.volume,watch:watch)
        update(.queued)
        guard !next.cancelled else { return }
        let report:@Sendable (VoiceTrialState) -> Void = { [weak self] state in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.trialRequest?.ticket === next,!next.cancelled else { return }
                if state.running {
                    if case .streaming=state { self.trialStreamed=true }
                    self.trialRequest?.phase=state
                    self.trialRequest?.update(state)
                } else { self.endTrial(state) }
            }
        }
        let send: (@Sendable ([Float])->Void)?
        #if os(iOS) // LiveVoice
        let trialVolume=settings.volume
        send = { frames in
            if !next.cancelled {
                if !frames.isEmpty { watch.observe(packetReady:true,at:ProcessInfo.processInfo.systemUptime) }
                driver.post { $0.offerTrial(frames,ticket:next,volume:trialVolume,since:start,watch:watch,update:report) }
            }
        }
        #else
        send=nil
        #endif
        workshop.makeTrial(paths:paths,stopped:{ next.cancelled },stream:send,watch:watch,progress:{ [weak self] state in
            guard state != .queued,!next.cancelled else { return }
            DispatchQueue.main.async { [weak self] in
                guard let request=self?.trialRequest, request.ticket === next,
                      !request.received,!next.cancelled,state != request.phase else { return }
                // Preserve the worker step even when streaming takes precedence on screen.
                switch state {
                case .checking: trace.advance(.checking)
                case .generating: trace.advance(.generating)
                case .preparing: trace.advance(.finalizing)
                default: break
                }
                if case .streaming=request.phase { return }
                self?.trialRequest?.phase=state
                request.update(state)
            }
        }) { [weak self] result in
            DispatchQueue.main.async { [weak self] in
                guard let self,let request=self.trialRequest,request.ticket === next,
                      !request.received,!next.cancelled else {
                    if case .success(let clip)=result { driver.post { _ in clip.remove() } }
                    return
                }
                self.trialRequest?.received=true
                switch result {
                case .failure(let reason):
                    self.endTrial(reason == .cancelled ? .cancelled : .failed(reason))
                case .success(let clip):
                    trace.advance(.delivered)
                    self.trialTiming=clip.timing
                    let ready=VoiceTrialState.preparing(inference:clip.inferenceMilliseconds)
                    switch request.phase {
                    case .streaming, .playing: break
                    default: if request.phase != ready { request.update(ready) }
                    }
                    driver.post { output in
                        guard !next.cancelled else { clip.remove();return }
                        #if os(iOS) // LiveVoice
                        if output.sealTrial(clip,for:next,watch:watch) { return }
                        #endif
                        output.playTrial(clip,ticket:next,volume:request.volume,since:request.start,watch:watch,update:report)
                    }
                }
            }
        }
        // The render has its own 90-second deadline. Bound a stalled model
        // call separately, without truncating an already delivered clip.
        DispatchQueue.main.asyncAfter(deadline:.now()+91) { [weak self,weak next] in
            guard let self,let next,self.trialRequest?.ticket === next,
                  self.trialRequest?.received==false else { return }
            self.endTrial(.failed(.timeout))
        }
    }

    func cancelVoiceTrial() { endTrial(.cancelled) }

    private func endTrial(_ state:VoiceTrialState) {
        guard let request=trialRequest else { return }
        trialRequest=nil
        let ticket=request.ticket
        ticket.cancel()
        mixer.post { $0.stopTrial(ticket) }
        if case .completed(let ms,_)=state,trialTiming?.inferenceMilliseconds==ms {
            trialTiming?.readout=request.watch.snapshot()
        }
        request.update(state)
    }
}

private extension AudioMixer {
    /// The mixer queue owns the temporary file, the player and its delegate.
    /// A release on any path, including teardown, removes only this trial.
    final class TrialOutput {
        let ticket:AudioTicket
        let clip:VoiceTrialClip
        let player:AVAudioPlayer
        let callback:AudioCompletion
        let since:TimeInterval
        let update:@Sendable (VoiceTrialState)->Void
        var announced=false
        var firstSound:Double?

        init(ticket:AudioTicket,clip:VoiceTrialClip,player:AVAudioPlayer,callback:AudioCompletion,
             since:TimeInterval,update:@escaping @Sendable (VoiceTrialState)->Void) {
            self.ticket=ticket
            self.clip=clip
            self.player=player
            self.callback=callback
            self.since=since
            self.update=update
        }
        deinit {
            player.delegate=nil
            player.stop()
            clip.remove()
        }
    }

    func stopTrial(_ token:AudioTicket) {
        if trialOutput?.ticket === token { trialOutput=nil }
        #if os(iOS) // LiveVoice
        if liveTrial?.token === token { liveTrial?.player.stop();liveTrial=nil }
        if blockedTrial === token { blockedTrial=nil }
        if committedTrial === token { committedTrial=nil }
        #endif
    }

    func playTrial(_ clip:VoiceTrialClip,ticket:AudioTicket,volume:Double,since:TimeInterval,watch:TrialWatch,
                   update:@escaping @Sendable (VoiceTrialState)->Void) {
        guard !ticket.cancelled,!paused,volume>0,activate(),
              clip.url.isFileURL,clip.firstSignalSeconds.isFinite,clip.firstSignalSeconds>=0,
              let player=try? AVAudioPlayer(contentsOf:clip.url),player.duration.isFinite,
              player.duration>clip.firstSignalSeconds,player.prepareToPlay(),!ticket.cancelled else {
            clip.remove()
            if !ticket.cancelled { update(.failed(.playback)) }
            return
        }
        let close:@Sendable (Bool)->Void = { [weak self] success in
            self?.post { driver in
                guard let active=driver.trialOutput,active.ticket === ticket,!ticket.cancelled else { return }
                driver.trialOutput=nil
                let done=VoiceTrialState.completed(inference:clip.inferenceMilliseconds,firstSound:active.firstSound)
                update(success ? done : .failed(.playback))
            }
        }
        let callback=AudioCompletion({ close(true) },failed:{ close(false) })
        trialOutput=TrialOutput(ticket:ticket,clip:clip,player:player,callback:callback,since:since,update:update)
        player.delegate=callback
        player.volume=Float(ticket.requestedLevel(or:volume) * calibration.master)
        player.isMeteringEnabled=true
        guard !ticket.cancelled,player.play() else {
            trialOutput=nil
            if !ticket.cancelled { sessionReady=false;update(.failed(.playback)) }
            return
        }
        observeTrial(ticket,watch:watch,until:ProcessInfo.processInfo.systemUptime+clip.firstSignalSeconds+1)
        queue.asyncAfter(deadline:.now()+player.duration+1) { [weak self,weak ticket] in
            guard let self,let ticket,self.trialOutput?.ticket === ticket,!ticket.cancelled else { return }
            self.trialOutput=nil
            update(.failed(.timeout))
        }
    }

    /// Measure only the test player, never the background score. The decoded
    /// onset alone is not evidence that the player reached a non-silent frame.
    private func observeTrial(_ token:AudioTicket,watch:TrialWatch,until deadline:TimeInterval) {
        guard let active=trialOutput,active.ticket === token,!token.cancelled else { return }
        let player=active.player
        let position=player.currentTime,now=ProcessInfo.processInfo.systemUptime
        if player.isPlaying,position.isFinite,position>0 {
            if now <= deadline { watch.observe(packetReady:false,at:now) }
            if now <= deadline,position>=active.clip.firstSignalSeconds,player.volume>0 {
                player.updateMeters()
                let level=player.averagePower(forChannel:0)
                if level.isFinite,level > -65,AVAudioSession.sharedInstance().outputVolume>0 {
                    active.firstSound=max(0,now-active.since)*1000
                }
            }
            if !active.announced || active.firstSound != nil {
                active.announced=true
                active.update(.playing(inference:active.clip.inferenceMilliseconds,firstSound:active.firstSound))
            }
        }
        if active.firstSound == nil,now<deadline {
            queue.asyncAfter(deadline:.now()+0.015) { [weak self,weak token] in
                if let token { self?.observeTrial(token,watch:watch,until:deadline) }
            }
        }
    }
}
#endif
#if os(iOS) // LiveVoice
private extension AudioMixer {
    /// One story line owns both the generation deadline and the output. Only
    /// switch ownership from the deadline once actual voiced PCM is playing.
    func awaitingFirstSample(_ item:AudioTicket) -> Bool {
        pendingNarration?.ticket === item && pendingNarration?.skippedStream == false
    }

    func offerFrames(_ samples:[Float], for item:AudioTicket, speaker:String,
                     channel:Int?, language:VoiceLanguage, originalPitch:Bool,
                     activity:@escaping @Sendable (Bool) -> Void,
                     prepared:@escaping @Sendable (AudioRack.Playback?) -> Void,
                     ended:@escaping @Sendable () -> Void) {
        guard !item.cancelled else { return }
        if ticket === item, let out=liveOutput {
            if !out.append(samples) { finished(item,failure:.decode) }
            return
        }
        guard let request=pendingNarration, request.ticket === item,
              !request.skippedStream, request.ready == nil else { return }
        // No late joining after a lost head, an interruption or an audio
        // device error. Let the ordinary verified full-file route finish.
        pendingNarration?.skippedStream=true
        guard !paused, !request.clock.expired(at:SpeechWaitClock.now) else { return }
        let value=request.settings
        let level=value.effectiveVolume(speaker,channel:channel,reference:false,independent:independentChannels)
        let shift=originalPitch ? 0 : value.pitch(for:speaker,language:language)
        guard level > 0, activate(), let out=LiveVoiceOutput(queue:queue,rate:value.playbackRate,
            volume:Float(level * calibration.master),semitones:shift,finished:{ [weak self,weak item] ok in
                guard let self, let item, self.ticket === item else { return }
                self.finished(item,failure:ok ? nil : .stalled)
            }) else { return }
        // Starting the graph itself can take time. Never play a stale head.
        guard !item.cancelled, !request.clock.expired(at:SpeechWaitClock.now),
              out.append(samples,startIf:{
                  // Apply any volume change that arrived during graph startup.
                  // A mute keeps the story clock advancing silently.
                  out.volume=Float(item.requestedLevel(or:level) * calibration.master)
                  return !item.cancelled && !request.clock.expired(at:SpeechWaitClock.now)
              }),
              !item.cancelled else { out.stop();return }
        request.protection?.cancel()
        pendingNarration=nil
        voiceActivationFailed=false
        ticket=item
        out.levelAtPlay={ [weak item,scale=calibration.master] prior in
            item?.resumeLevel(prior,scale:scale)
        }
        liveOutput=out
        currentSpeaker=speaker
        currentChannel=channel
        speed=value.playbackRate
        libraryPlayback=false
        effectPreview=false
        voiceGain=calibration.master
        speaking=true
        resumeVoice=false
        onEnd=ended
        item.notePrediction(.selected)
        request.started(request.clock.elapsed(at:SpeechWaitClock.now))
        liveDelivery = { duration,rate in
            guard let duration else { prepared(nil);return }
            prepared(.init(language:language,requested:language,semitones:shift,
                           duration:duration/rate,mediaDuration:duration,usedPitchUnit:true,isAI:true))
        }
        out.onBuffering={ activity(!$0) }
        activity(true)
    }

    /// The duration is unknowable before the generator closes. Use the PCM
    /// actually queued, since the final AAC can have shorter internal pauses.
    func validateFrames(_ item:AudioTicket) {
        guard ticket === item, !item.cancelled, let out=liveOutput, !out.sealed else { return }
        let send=liveDelivery
        liveDelivery=nil
        send?(out.duration,speed)
        out.seal()
    }

    func recoverFrames(_ take: AudioTicket) {
        guard let out=liveOutput, ticket === take, !take.cancelled, !paused, !out.running else { return }
        sessionReady=false
        if !activate() || !out.recover() { finished(take,failure:.interrupted) }
    }

    func liveTime(_ item:AudioTicket) -> Double? {
        guard ticket === item, !item.cancelled, let out=liveOutput, out.hasAudio else { return nil }
        return out.position
    }
}
#endif
#if os(iOS) // LiveVoice
private extension AudioMixer {
    struct LiveTrial {
        let token:AudioTicket
        let player:LiveVoiceOutput
        let start:TimeInterval
        let onset:Double
        let update:@Sendable (VoiceTrialState)->Void
        var firstSound:Double?
        var inference:Double?
    }

    /// The normal fully verified AAC trial remains usable if this route
    /// cannot start. Once audible, a trial may never start again from zero.
    func offerTrial(_ frames:[Float], ticket:AudioTicket, volume:Double, since:TimeInterval,watch:TrialWatch,
                    update:@escaping @Sendable (VoiceTrialState)->Void) {
        guard !ticket.cancelled, blockedTrial !== ticket else { return }
        if let live=liveTrial, live.token === ticket {
            if !live.player.append(frames,startIf:{ !ticket.cancelled }) {
                blockedTrial=ticket
                live.player.stop()
                liveTrial=nil
                update(.failed(.playback))
            }
            return
        }
        blockedTrial=ticket
        guard !paused, liveTrial == nil, trialOutput == nil, volume>0,
              let onset=VoiceTrial.firstSignal(frames), activate(),
              let player=LiveVoiceOutput(queue:queue,rate:1,volume:Float(ticket.requestedLevel(or:volume)*calibration.master),
                                         semitones:0,finished:{ [weak self,weak ticket] ok in
                  guard let self, let ticket, !ticket.cancelled, let active=self.liveTrial,
                        active.token === ticket else { return }
                  self.liveTrial=nil
                  self.blockedTrial=ticket
                  if ok, let inference=active.inference {
                      active.update(.completed(inference:inference,firstSound:active.firstSound))
                  } else { active.update(.failed(.playback)) }
              }) else { return }
        player.measureSignal()
        player.observeOutput(AVAudioSession.sharedInstance().outputVolume>0)
        guard !ticket.cancelled, player.append(frames,startIf:{
            let current=ticket.requestedLevel(or:volume)
            guard current>0 else { return false }
            player.volume=Float(current * calibration.master)
            return !ticket.cancelled
        }), !ticket.cancelled else { player.stop();return }
        blockedTrial=nil
        committedTrial=ticket
        player.levelAtPlay={ [weak ticket,scale=calibration.master] prior in
            ticket?.resumeLevel(prior,scale:scale)
        }
        liveTrial=LiveTrial(token:ticket,player:player,start:since,onset:onset,update:update)
        player.onBuffering={ [weak self,weak ticket] waiting in
            guard let self, let ticket, !ticket.cancelled, let live=self.liveTrial,
                  live.token === ticket else { return }
            if waiting { watch.buffering() }
            if let ms=live.inference {
                live.update(waiting ? .preparing(inference:ms)
                                    : .playing(inference:ms,firstSound:live.firstSound))
            } else {
                live.update(waiting ? .generating : .streaming(firstSound:live.firstSound))
            }
        }
        update(.streaming(firstSound:nil))
        measureTrial(ticket,watch:watch,until:ProcessInfo.processInfo.systemUptime+onset+2)
    }

    private func measureTrial(_ item:AudioTicket,watch:TrialWatch,until:TimeInterval) {
        guard let live=liveTrial, live.token === item, !item.cancelled else { return }
        let now=ProcessInfo.processInfo.systemUptime
        guard now <= until else { return }
        let audible=live.player.volume>0 && AVAudioSession.sharedInstance().outputVolume>0
        live.player.observeOutput(audible)
        let position = audible && live.player.hasAudio ? live.player.position : nil
        if let position, position>0 { watch.observe(packetReady:false,at:now) }
        if let position, position>=live.onset, live.player.renderedSignal {
            let first=max(0,now-live.start)*1000
            liveTrial?.firstSound=first
            if let ms=live.inference { live.update(.playing(inference:ms,firstSound:first)) }
            else { live.update(.streaming(firstSound:first)) }
        } else if now < until {
            queue.asyncAfter(deadline:.now()+0.015) { [weak self,weak item] in
                if let item { self?.measureTrial(item,watch:watch,until:until) }
            }
        }
    }
    func sealTrial(_ clip:VoiceTrialClip, for item:AudioTicket, watch:TrialWatch) -> Bool {
        guard committedTrial === item else { return false }
        clip.remove()
        guard let active=liveTrial, active.token === item, !active.player.sealed else { return true }
        liveTrial?.inference=clip.inferenceMilliseconds
        // The final append has run on this queue. seal() may finish synchronously.
        watch.seal(refills:active.player.underruns)
        active.player.seal()
        // Sealing an already drained graph can complete it synchronously.
        // A parked tail still has to regain the output before claiming play.
        if liveTrial?.token === item {
            active.update(active.player.hasAudio
                ? .playing(inference:clip.inferenceMilliseconds,firstSound:active.firstSound)
                : .preparing(inference:clip.inferenceMilliseconds))
        }
        return true
    }
    func restoreTrial(_ item:AudioTicket) {
        guard !item.cancelled, !paused, let active=liveTrial,active.token === item,
              !active.player.running else { return }
        if !activate() || !active.player.recover() {
            blockedTrial=item
            active.player.stop()
            liveTrial=nil
            active.update(.failed(.playback))
        }
    }
}
#endif
