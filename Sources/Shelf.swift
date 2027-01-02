import SwiftUI
import Combine
import AVFoundation
import UIKit

enum Pace { case manual, automatic, skip }
enum SkipSource {
    case button, longPress, control, singleStep
    var held: Bool { self == .longPress || self == .control }
}

@MainActor
final class Shelf: ObservableObject {
    @Published private(set) var index: StoryIndex?
    @Published private(set) var engine: ReaderCore?
    @Published private(set) var paths: MediaPaths?
    // Keep the mutable directory on the main actor. SwiftUI needs one
    // invalidation per edit, not a published copy of the entire dictionary.
    private var slotPages = ShelfPaging<Bookmark>()
    private(set) var latestQuickSlot: Int?
    var latestQuickRecord: Bookmark? { latestQuickSlot.flatMap { slots[$0] } }

    // Live checkpoints are frequent. Rebuild the pointer only when a relevant
    // card actually changes, including deletes, cloud merges and overwrites.
    private func updateQuickSlot(_ number: Int, _ value: Bookmark?) {
        if number == latestQuickSlot || number == Self.quickSlot || value?.isQuickSave == true {
            latestQuickSlot = SaveBank.latestQuick(in: slots)
        }
    }
    private(set) var slots: [Int: Bookmark] {
        get { slotPages.records }
        set {
            #if os(iOS)
            cloudDelivery?.replace()
            #endif
            objectWillChange.send()
            retireManualReplies()
            slotPages.replace(newValue)
            latestQuickSlot = SaveBank.latestQuick(in:newValue)
        }
    }
    private func setSlot(_ number: Int, _ value: Bookmark?) {
        objectWillChange.send()
        slotPages.set(value, at: number)
        updateQuickSlot(number, value)
        #if os(iOS)
        if cloudDelivery?.key == number { cloudDelivery?.replace() }
        cloudSaves?.changed(number,erased:value == nil)
        #endif
    }
    @Published private(set) var recentManual: Int?
    @Published private(set) var visited: Set<String> = []
    @Published private(set) var prefs = Preferences() {
        didSet {
            // Switching visible languages retires the old touch and key
            // targets, but does not change the active voice lookup.
            if oldValue.subtitles != prefs.subtitles {
                retireInputTargets()
                pageCount = 1
                subpage = 0
                pageLengths = []
            }
            audio.volumes(prefs)
            if let actor=pendingPreviewActor,
               oldValue.speechLanguage(for:actor) != prefs.speechLanguage(for:actor) ||
               (actor == NarrationCatalog.actor && oldValue.narrationMode != prefs.narrationMode) {
                recoveryRequest = nil
            }
            // Changing this actor can also supersede an already finished
            // preview. Do not pin the inspector to its caption or a late job.
            if requestedPreviewLanguage != nil, let index, let sample=index.line(spokenID) {
                let actor=index.speechIdentity(for:sample)
                if oldValue.speechLanguage(for:actor) != prefs.speechLanguage(for:actor) ||
                    (actor == NarrationCatalog.actor && oldValue.narrationMode != prefs.narrationMode) {
                    requestedPreviewLanguage=nil
                    if previewing { stopAudition() }
                }
            }
            let features = readerFeatures
            let retime = oldValue.speed != prefs.speed || oldValue.typeDelay != prefs.typeDelay ||
                oldValue.textSpeed(for:features) != prefs.textSpeed(for:features)
            let motionChanged = oldValue.reducedMotion != prefs.reducedMotion
            if retime || motionChanged {
                if retime { pageTimings = [] }
                revealPart = nil
                revealUntil = 0
            }
            if pace == .automatic, retime || motionChanged ||
                oldValue.autoWait(for:features) != prefs.autoWait(for:features) {
                automaticRevision &+= 1
                schedule()
            }
            // A default change is a view update, not an edit to the book.
            if resolvingLanguage { return }
            if readingFile || oldValue != prefs {
                if !readingFile {
                    sharedScreen?.edit(from:oldValue, to:prefs)
                    publishSettings()
                }
                preferencesWriteback.submit(personalSettings, key:prefsKey, immediate:readingFile)
            }
            // Keep Files writes coalesced during a drag, but checkpoint
            // every change in the local per-work record immediately.
            if !readingFile, oldValue.speed != prefs.speed { preferencesWriteback.flush() }
            // Do not debounce a discrete display choice with an earlier
            // slider drag. Persist the private checkpoint now and let the
            // existing serial file queue complete its coordinated write.
            if !readingFile, prefs.changedSwitches(from:oldValue) { flushSettings() }
        }
    }

    @Published private var panels = ReaderPanels() {
        // A delayed audio retry belongs to one visit, even when the same
        // panel is closed and reopened before the session is ready.
        didSet {
            if oldValue.current != panels.current || oldValue.editorPath != panels.editorPath {
                audioFocusRevision &+= 1
            }
        }
    }
    private var captionOnReturn: (page:UUID,id:String)?
    private var carriedPlace: String?
    @Published private(set) var captionRevision=0
    // Snapshot at presentation, before persisting the visit. Relayout of
    // the same sentence must never turn a first reading into a repeat.
    @Published private(set) var captionWasRead=false
    private var settingsOnEntry: Preferences?
    var canRevertSettings: Bool { settingsOnEntry.map { $0 != prefs } ?? false }
    var panel: ReaderPanel? { panels.current }
    var editorPanel: ReaderPanel? { panels.editor }
    var menuInPath: Bool { panels.containsMenu }
    var panelHasParent: Bool { panels.hasParent }
    @Published var hidden = false {
        didSet { if hidden != oldValue { moveInputBoundary() } }
    }
    @Published private(set) var dialogueHidden = false {
        didSet { if dialogueHidden != oldValue { moveInputBoundary() } }
    }
    @Published var selectFile = false {
        didSet { if oldValue != selectFile { moveInputBoundary() } }
    }
    private(set) var alertVisit: UInt64 = 0 {
        didSet { moveInputBoundary() }
    }
    // Controller events may already be waiting for their first main-actor
    // turn. Match the event against the last change of input ownership, not
    // ordinary playback ticks, counters or volume feedback.
    private(set) var inputChangedAt: UInt64 = 0
    private var replaySearch: Task<Dialogue?,Never>?
    private var replayBoundary: UInt64 = 0
    // A confirm sampled before Pause must not turn the page afterwards.
    // Keep the text view and its scroll position on an ordinary mode switch.
    private(set) var physicalInputChangedAt: UInt64 = 0
    private func retirePhysicalInput() {
        physicalInputChangedAt = max(DispatchTime.now().uptimeNanoseconds, physicalInputChangedAt &+ 1)
    }
    // GalleryImage can hand a restore to the gallery's own toolbar.
    // Retire held keys and queued pad input once, without retiring the image.
    func changePictureTools(_ update: () -> Void) {
        let prior = physicalInputChangedAt
        update()
        if physicalInputChangedAt == prior { retirePhysicalInput() }
    }
    private func retireInputTargets() {
        retirePhysicalInput()
        inputChangedAt = physicalInputChangedAt
    }
    private func moveInputBoundary() {
        replaySearch?.cancel()
        retireInputTargets()
        replayBoundary = inputChangedAt
    }
    @Published var alert: String? {
        didSet {
            alertVisit &+= 1
            if alert != nil { clearJournalNotice() }
        }
    }
    @Published private var noteText: String?
    private var displayedPhoto:(origin:PhotoOrigin,surface:PhotoSurface?,attempt:UInt64)?
    private var pendingPhotoFeedback:(@MainActor () -> Void)?
    private(set) var note: String? {
        get {
            if let shown=displayedPhoto,
               !foreground || exitCommitted || shown.attempt != photoAttempt ||
                photoOrigin(shown.surface) != shown.origin { return nil }
            return noteText
        }
        set {
            displayedPhoto=nil
            noteText=newValue
            if newValue != nil {
                pendingPhotoFeedback=nil
                noteOwner=(audioFocusRevision,page)
                noteEvent &+= 1
            }
        }
    }
    private var noteOwner:(UInt64,UUID)?
    private(set) var noteEvent:UInt64=0
    private var spokenOutput:UInt64?
    var currentOutputWarning:Bool {
        guard let pending=playbackNotice else { return false }
        return pending.bus == .output && pending.timer == noteTask
    }
    var blocksVolumeFeedback:Bool {
        note != nil && (!currentOutputWarning ||
            (noteOwner?.0 == audioFocusRevision && noteOwner?.1 == page))
    }

    /// An output warning follows the exact visit and page that requested it.
    func presentedNotice(sheet visit:UInt64? = nil) -> String? {
        guard currentOutputWarning else { return visit == nil ? note:nil }
        guard blocksVolumeFeedback, foreground, !workspacePaused,
              !loading, alert == nil, progress == nil else { return nil }
        let presented=panel != nil && (classic == nil || panel == .works)
        if let visit { return presented && sheetVisit==visit ? note:nil }
        return presented ? nil:note
    }

    func claimOutputSpeech(_ event:UInt64, sheet:UInt64?) -> Bool {
        guard event == noteEvent, spokenOutput != event, currentOutputWarning,
              presentedNotice(sheet:sheet) != nil else { return false }
        spokenOutput=event
        return true
    }
    @Published private(set) var pace: Pace = .manual {
        didSet {
            if oldValue != pace { retirePhysicalInput() }
            if readingHold == nil && (oldValue == .automatic) != (pace == .automatic) {
                audio.setAutomaticReading(pace == .automatic)
            }
        }
    }
    @Published private(set) var historyScroll = 0
    private(set) var historySingleStep=false
    private var keySkip=KeyboardSkip()
    @Published private(set) var choiceFocus: Int? {
        didSet { if choiceFocus != oldValue { moveInputBoundary() } }
    }
    private var choiceByHover = false {
        didSet { if choiceByHover != oldValue { moveInputBoundary() } }
    }
    struct ChoicePresentation: Equatable {
        let page:UUID
        let panelVisit:UInt64
        let generation:UInt64
    }
    private var choiceGeneration:UInt64 = 0 {
        didSet { moveInputBoundary() }
    }
    var choicePresentation:ChoicePresentation {
        ChoicePresentation(page:page,panelVisit:audioFocusRevision,generation:choiceGeneration)
    }
    var keyboardChoice:Int? { choiceByHover ? nil : choiceFocus }
    private var skipSource = SkipSource.button {
        didSet { touchSkipOwner = skipSource == .longPress ? UUID() : nil }
    }
    // One finger owns one hold across page changes. A replacement Control,
    // button or second long press must survive the earlier release.
    private(set) var touchSkipOwner: UUID?
    // Only a visible, still-current choice can consume this transient intent.
    private var pendingPace: (page:UUID, mode:Pace, automaticAfterSkip:Bool)?

    // Fast forward temporarily owns the clock, never the work preference.
    // An untouched page keeps its current take even on a very short press.
    private var automaticAfterSkip = false
    private struct SkippedCaption {
        let page: UUID
        let needsScore: Bool
    }
    private var skippedCaption: SkippedCaption?

    // The preference belongs to the work. The permission to turn a page is
    // deliberately process-local: relaunching must never skip the first line.
    private var automaticKey: String { prefsKey + ".automatic" }
    @Published private var prefersAutomatic = false
    // The button reflects the saved selection even when a menu, suspension
    // or a cold launch prevents the transport from running.
    var automaticSelected: Bool { prefersAutomatic || pace == .automatic }
    private var awaitingFirstTake: UUID?
    private var activatedWorks = Set<String>()
    private var automaticArmed: Bool { prefersAutomatic && activatedWorks.contains(automaticKey) }

    /// A temporary obstruction owns no turn. Save elapsed *reading* time
    /// rather than an absolute deadline which would run behind the obstruction.
    private struct ReadingHold {
        let page: UUID
        let part: Int
        let elapsed: TimeInterval?
        var caption: SkippedCaption? = nil
    }
    private var readingHold: ReadingHold? {
        didSet {
            // Preserve the same three-second automatic budget over a hold.
            if pace != .automatic, (oldValue == nil) != (readingHold == nil) {
                audio.setAutomaticReading(readingHold != nil)
            }
        }
    }

    /// While a panel is open the visible playback state belongs to its own
    /// audition. The corresponding audio transport stays parked in AudioRack.
    private struct PanelReading {
        let page: UUID
        let spoken: String?
        let live: String?
        let take: AudioRack.Playback?
        let detached: Bool
    }
    private var panelReading: PanelReading?
    // A pending nil key is a scripted stop. No pending command means leave
    // the mixer alone. While skipping, only the last visible cue matters.
    private struct SkippedScore { let key: String? }
    private var skippedScore: SkippedScore?
    @Published private var workspacePaused = false {
        didSet { if oldValue != workspacePaused { choiceGeneration &+= 1 } }
    }
    @Published private(set) var sampleAuditionActive = false
    @Published private(set) var voiceTrial = VoiceTrialState.idle
    var canStopAudition: Bool {
        voiceTrial.running || trialRecovery != nil || sampleAuditionActive ||
            editorRecovery == audioFocusRevision || (previewing && audio.speaking)
    }
    @Published private(set) var loading = true
    @Published private(set) var loadingMessage: String?
    @Published private(set) var progress: ImportProgress?
    @Published private(set) var playback: AudioRack.Playback?
    @Published private(set) var spokenID: String?
    // A permit only grants eligibility. Remember a source after the mixer
    // actually started it, and keep that observation after playback ends.
    // The dictionary belongs to this loaded script; row rendering performs
    // no filesystem, catalog or model lookup.
    private var localReplaySources: [String:(actor:String, language:VoiceLanguage)] = [:]

    func historyReplayUsesAI(_ line:Dialogue) -> Bool {
        guard let source=localReplaySources[line.id],
              prefs.speechLanguage(for:source.actor) == source.language,
              source.actor != NarrationCatalog.actor || prefs.narrationMode != .off else { return false }
        return true
    }

    private func noteLocalReplay(_ id:String, actor:String, language:VoiceLanguage) {
        guard panel == nil || panel == .history,
              prefs.speechLanguage(for:actor) == language else { return }
        if let previous=localReplaySources[id], previous.actor == actor,
           previous.language == language { return }
        // Callers also publish the active playback or stream ID this turn.
        localReplaySources[id]=(actor,language)
    }
    private var requestedPreviewLanguage: VoiceLanguage?
    @Published private var liveVoiceID: String?
    /// Output volume belongs to the system. Track only crossing zero, never
    /// multiply it into a player gain or persist it in a project preference.
    @Published var systemOutputMuted = false
    private var audioSuspended: Bool { interrupted || !foreground || workspacePaused }
    var filmPlaybackActive: Bool { !audioSuspended }
    @Published private(set) var filmPauseRevision: UInt64 = 0
    // A brief inactive/active pair can coalesce into a single SwiftUI pass.
    // Subscribers need each transport edge, including a denial before resume.
    private(set) lazy var filmPlaybackChanges: AnyPublisher<(active:Bool, pauseRevision:UInt64),Never> = {
        Publishers.CombineLatest4($foreground, $interrupted, $workspacePaused, $filmPauseRevision)
            .map { state in
                (active:state.0 && !state.1 && !state.2, pauseRevision:state.3)
            }
            .removeDuplicates { $0.active == $1.active && $0.pauseRevision == $1.pauseRevision }
            .eraseToAnyPublisher()
    }()
    private var interruptionWhileInactive = false
    private(set) var soundingID: String? {
        get { audioSuspended || audio.voiceMuted || systemOutputMuted ? nil : liveVoiceID }
        set {
            liveVoiceID = newValue
            if newValue != nil { confirmPlayback() }
        }
    }
    var textConcealed: Bool {
        dialogueHidden || entrance != nil || authoredInsert != nil || engine?.atWait == true ||
            (prefs.hideDuringSpeech && soundingID != nil && soundingID == line?.id)
    }
    #if targetEnvironment(simulator)
    @Published private(set) var proofLog = ""
    @Published var counterVisible: Bool?
    @Published var lastExportCheck = ""
    private var meteredEvents = 0
    @Published private(set) var latestMeteredEvent = ""
    #endif
    var exportCheck: String {
        #if targetEnvironment(simulator)
        if let visible = counterVisible {
            return (visible ? "HUD-on " : "HUD-off ") + lastExportCheck
        }
        #endif
        return ""
    }
    var rateDescription: String {
        #if targetEnvironment(simulator)
        if !proofLog.isEmpty { return prefs.rateLabel+" "+proofLog }
        #endif
        return prefs.rateLabel
    }
    var historyFeedback: String {
        if previewing {
            if audio.speaking && !foreground { return "应用在后台，配音已暂停" }
            if audio.speaking && audioSuspended { return "配音已暂停" }
            if audio.speaking && audio.voiceMuted { return "当前配音音量为零" }
            if audio.speaking && systemOutputMuted { return "系统音量为零" }
            if soundingID != nil {
                return "正在播放 · " + (playbackNote ?? "配音")
            }
            if playback == nil { return playbackNote ?? (audio.speaking ? "准备播放…" : "已停止播放") }
            if audio.speaking { return "准备播放…" }
            return "播放完毕 · 点击可重播"
        }
        return "点击有声台词或重播按钮试听"
    }
    var historyValue: String {
        #if targetEnvironment(simulator)
        if !latestMeteredEvent.isEmpty { return latestMeteredEvent }
        #endif
        return ""
    }
    func cycleSpeed() { prefs.cycleSpeed() }
    func changeRate(_ value: Double) { prefs.speed=value.clamped(to:0.5...2) }
    @Published private(set) var playbackNote: String?
    @Published private(set) var page = UUID() {
        didSet { if page != oldValue { moveInputBoundary() } }
    }
    @Published private(set) var previewing = false
    @Published private(set) var classic: ClassicSkin?
    @Published var classicWrite = false
    @Published var filePage = 0
    @Published private(set) var fileMemos:[Int:String] = [:] {
        didSet { slotPages.setMemoPages(fileMemos.keys) }
    }
    var pageMemo:String { fileMemos[filePage] ?? "" }
    /// A transport stop ends playback, while the highlighted row remains selected.
    @Published private(set) var selectedTrack: Int? = 0
    @Published private(set) var musicIndex: Int?
    @Published private(set) var musicPaused = false
    @Published private var musicReady = false
    enum TrackState: String {
        case stopped = "已停止", preparing = "准备中", paused = "已暂停"
        case muted = "音乐音量为零", playing = "正在播放"
        case systemMuted = "系统音量为零"
    }
    var trackState: TrackState {
        guard musicIndex != nil else { return .stopped }
        if musicPaused || audioSuspended { return .paused }
        guard musicReady else { return .preparing }
        guard prefs.musicVolume > 0 else { return .muted }
        return systemOutputMuted ? .systemMuted : .playing
    }
    static let quickSlot = SaveBank.quick
    // The archive browser is above the startup decision. Keep the choice
    // pending while it owns the screen, without blocking the picture tools.
    @Published private var pendingResumeDecision = false
    var resumePrompt: Bool {
        get { pendingResumeDecision && panel != .bookmarks }
        set { pendingResumeDecision = newValue }
    }
    @Published private(set) var launchSelector: ControlAtlas.LaunchChoice?
    @Published private(set) var insertStep: Int? {
        didSet { if oldValue != insertStep { changePhotoContent() } }
    }
    private var insertTask: Task<Void,Never>?
    @Published private(set) var authoredInsert: InsertPlayback?
    struct Entrance {
        var sequence: StageSequence
        var started: TimeInterval
        let previous: FrameSpec?
        var change: StageSequence.Change?
        var stopMS: Int?
        var pausedAt: TimeInterval?
        var elapsed: Int {
            max(0,Int(((pausedAt ?? ProcessInfo.processInfo.systemUptime) - started) * 1000))
        }
        mutating func pause(at now:TimeInterval) {
            if pausedAt == nil { pausedAt = now }
        }
        mutating func resume(at now:TimeInterval) {
            if let pausedAt { started += max(0,now - pausedAt) }
            pausedAt = nil
        }
        var visibleOverride: FrameSpec? {
            if let change { return change.picture }
            return previous
        }
        var remainingFade: Int { change?.remainingFade(at:elapsed) ?? 0 }
        func sample() -> StageSequence.Sample {
            sequence.sample(milliseconds:elapsed)
        }
    }
    @Published private(set) var entrance: Entrance?
    private var entranceTask: Task<Void,Never>?
    private var stageSound: StageSoundCursor?
    // Losing audio permission cancels this page's queued sounds. The visual
    // transition still owns its read mark, unlocks and replay return path.
    private var silentArrival: UUID?
    private(set) var indicatorFade: StageIndicator.Fade?
    /// Register-driven scores persist until a command changes them. Do not
    /// enqueue another file lookup (or cancel a pending start) on every line.
    private var needsStageScore = true
    private var lastPulse = -Double.infinity
    var activeFrame: FrameSpec {
        if let clip=authoredInsert {
            if clip.plan.sourceTimed == true && line?.insert == nil { return clip.base }
            return clip.frame
        }
        if let picture = entrance?.visibleOverride { return picture }
        if let end = engine?.closingCommand, end.kind == .blackout { return FrameSpec(opaque:end.color ?? 0) }
        return FrameSpec(line, flags:engine?.cursor.flags ?? [:], step:insertStep)
    }
    @Published var subpage = 0 {
        didSet {
            if subpage != oldValue { changePhotoContent() }
            // Once the reader has moved by hand, leave that page alone until
            // a new take (including an explicit replay of this same line).
            // Reflow may remove the old page. Only moves between two valid
            // pages of the same layout should detach the voice clock.
            guard subpage != oldValue, !movingWithVoice, pageCount > 1, oldValue < pageCount,
                  pace == .manual, audio.speaking, !previewing, spokenID == line?.id else { return }
            detachedVoice = audio.voiceCycle
            voicePageOwner = nil
        }
    }
    private var movingWithVoice = false
    private var detachedVoice: UInt64?

    var voicePageCycle: UInt64? {
        guard canRead, pace != .skip, !audioSuspended, !textConcealed,
              !previewing, audio.speaking, !audio.voiceMuted, let id = spokenID,
              id == line?.id, detachedVoice != audio.voiceCycle else { return nil }
        return audio.voiceCycle
    }

    /// Owned by the visible text plate's task. Only page transitions publish
    /// changes and checkpoint the reader. The last page uses the existing
    /// automatic-play completion wait and the game's normal post-speech delay.
    func followVoicePages(_ plan: VoicePagePlan, token: UUID, cycle: UInt64) async {
        guard !Task.isCancelled, token == page, cycle == voicePageCycle else { return }
        let owner = UUID()
        voicePageOwner = (owner,token)
        autoTask?.cancel()
        defer {
            if voicePageOwner?.id == owner {
                voicePageOwner = nil
                if page == token, pace == .automatic { schedule() }
            }
        }
        var misses = 0
        var reached = 0
        while !Task.isCancelled {
            // Generated narration may still be preparing. Keep its first page
            // in place without occupying the mixer or advancing the old timer.
            let waitingForTake = playback == nil
            let sample = waitingForTake ? nil : await audio.voicePosition(for:cycle)
            guard !Task.isCancelled, voicePageOwner?.id == owner, token == page,
                  cycle == voicePageCycle, pageLengths == plan.lengths else { return }
            let sleep: Double
            if let sample {
                misses = 0
                // Do not flicker backwards on a one-frame timebase correction.
                reached = max(reached, plan.page(at:sample.seconds / sample.duration))
                if subpage != reached {
                    movingWithVoice = true
                    subpage = reached
                    movingWithVoice = false
                    updateCheckpoint()
                }
                guard reached + 1 < plan.ends.count else { return }
                let next = plan.ends[reached] * sample.duration
                sleep = min(0.45, max(0.016, (next - sample.seconds) / sample.rate))
            } else if waitingForTake {
                sleep = 0.08
            } else {
                // A player node may briefly lack a timestamp during warmup.
                // A permanently unavailable clock leaves ordinary paging intact.
                misses += 1
                guard misses < 6 else { return }
                sleep = 0.04
            }
            do { try await Task.sleep(nanoseconds:UInt64(sleep * 1_000_000_000)) }
            catch { return }
        }
    }
    // A photo belongs to one page and one presentation. Keep the file
    // operation independent of transient UI, including late authorization.
    struct PhotoOrigin: Equatable {
        let page:UUID
        let panelVisit:UInt64
        let content:UInt64
        let surface:UInt64?
        let skin:ObjectIdentifier?
    }
    private var photoRevision:UInt64 = 0 {
        didSet { moveInputBoundary() }
    }
    private func changePhotoContent() { photoRevision &+= 1 }
    func photoOrigin(_ surface:PhotoSurface?) -> PhotoOrigin {
        PhotoOrigin(page:page,panelVisit:audioFocusRevision,content:photoRevision,
                    surface:surface?.revision,skin:classic.map { ObjectIdentifier($0) })
    }
    @Published var exporting = false {
        didSet {
            if exporting && !oldValue { photoAttempt &+= 1 }
            if !exporting && deferredArtwork { revisitArtwork() }
            if oldValue && !exporting { resumeHeldPace() }
        }
    }
    private var photoAttempt:UInt64=0
    @Published private(set) var artworkVisit:UInt64=0
    // Keep the delivery key stable while an existing Photos request owns it.
    // A refresh barrier only suppresses a new action on the same writable roots.
    @Published var preparingArtwork:[URL]?
    func preparingArtwork(at roots:[URL]) -> Bool {
        preparingArtwork == roots || deferredArtwork
    }
    private var deferredArtwork=false
    func revisitArtwork() {
        // A system photo prompt can reactivate this scene. Keep its
        // original delivery valid through success/error reporting.
        deferredArtwork=exporting
        if !deferredArtwork { artworkVisit &+= 1 }
    }
    @Published private(set) var seenVariants: Set<String> = []
    @Published private(set) var choiceHistory: Set<String> = []
    var controlFlags: Set<Int> {
        Set((index?.story.theme?.controls?.unlocks ?? []).compactMap {
            choiceHistory.contains($0.marker) ? $0.flag : nil
        })
    }
    @Published private(set) var readingMemory = false
    private struct CreditContinuation {
        let origin: Cursor
        let destination: ReaderCore
        let selected: [String]
    }
    private var creditContinuation: CreditContinuation?
    var storyCredits: Bool { creditContinuation != nil && panel == .credits }
    private var openingPending = false
    @Published var recallGroup: String?
    private(set) var recallFocus: String?
    // A route temporarily destroys the entire directory view. SceneStorage
    // can coalesce writes when that happens in the button event itself.
    // Keep a synchronous, per-window copy for the live return as well.
    var directoryReturn: String?
    private struct RecallReturn {
        let panels: ReaderPanels
        let reader: ReaderCore?
        let live: Bookmark?
        let chapterJump: Bool
    }
    private var recallReturn: RecallReturn?
    private var recallSlot: Int?
    private var acceptsPictureGrant = false
    private var selectionsDirty = false
    @Published private(set) var revealNow = false {
        didSet {
            // A pending confirm sampled while text was drawing must not skip the revealed page.
            if revealNow && !oldValue { retirePhysicalInput() }
        }
    }
    private var revealUntil = 0.0
    private var revealPart: Int?
    private var activeReveal: (id:UUID, token:UUID, part:Int)?
    // Retiming or rejoining the same take can preserve both its page
    // and voice ticket while a queued position still belongs to the prior clock.
    private var automaticRevision: UInt64 = 0
    private var automaticWindow:(token:UUID,part:Int,start:Double,duration:Double,delay:Bool)?
    // A rate change re-registers captions. Keep elapsed inter-line time
    // separate from the reveal window that those callbacks overwrite.
    private var delayOrigin:(token:UUID,part:Int,cycle:UInt64,start:Double,rate:Double)?
    private var voicePageOwner: (id:UUID, token:UUID)?
    private var waitingForCaption:Bool {
        voicePageOwner?.token == page || (activeReveal?.token == page && activeReveal?.part == subpage)
    }
    /// Keep automatic advance behind the last drawing update even if the
    /// main actor was busy when the nominal deadline expired.
    func beginReveal(_ duration:Double, token:UUID, part:Int) -> UUID? {
        guard page == token, subpage == part else { return nil }
        let id = UUID()
        activeReveal = (id,token,part)
        setRevealDeadline(duration,token:token,part:part)
        return id
    }
    func finishReveal(_ id:UUID, completed:Bool) {
        guard let active = activeReveal, active.id == id else { return }
        activeReveal = nil
        guard page == active.token, subpage == active.part else { return }
        if completed && readerFeatures.messageStyle != nil {
            let wait = prefs.thirdAutoWait / (1000 * prefs.playbackRate)
            if wait < 1.0/60 {
                let now = ProcessInfo.processInfo.systemUptime
                revealUntil = max(revealUntil,now + 1.0/60 - wait)
            }
        }
        if pace == .automatic { schedule() }
    }
    func setRevealDeadline(_ duration:Double, token:UUID, part:Int) {
        guard page == token, subpage == part else { return }
        let now = ProcessInfo.processInfo.systemUptime
        revealPart = part
        revealUntil = now + max(0,duration)
        automaticWindow = (token,part,now,max(0,duration),false)
        if pace == .automatic { schedule() }
    }
    var readerFeatures: ReaderFeatures { index?.readerFeatures ?? ReaderFeatures() }
    var independentConfirmations: Bool { readerFeatures.independentConfirmations != nil }
    var fadesEnabled: Bool { prefs.option(.fades,for:readerFeatures) }
    func readerBinding(_ option: ReaderFeatures.Option) -> Binding<Bool> {
        Binding(get:{ self.prefs.option(option,for:self.readerFeatures) },
                set:{ enabled in
                    self.prefs.setOption(option,enabled,for:self.readerFeatures)
                    if option == .animations { self.applyStorySettings() }
                })
    }
    func confirmBinding(_ key:ConfirmationKind, quick: Bool = false) -> Binding<Bool> {
        Binding(get:{ self.prefs.confirm(key,quick:quick) },set:{ value in
            if quick {
                if self.independentConfirmations { self.prefs.setQuickConfirm(key,value) }
            } else {
                self.prefs.setConfirm(key,value,independent:self.independentConfirmations)
            }
        })
    }
    func setAllConfirmations(_ value:Bool) {
        var options=prefs
        options.setAllConfirmations(value,independent:independentConfirmations,
                                    chapters:index?.story.theme?.usesChapterNavigation == true)
        prefs=options
    }
    func setChoice(_ name:String,_ offset:Int) { prefs.choose(name,offset) }
    func navigate(_ kind:ConfirmationKind) {
        guard var next=engine, next.permitsNavigation(kind) else { return }
        let origin=next.cursor
        do {
            let passage=try next.navigate(kind,preferences:prefs)
            let markers = readingMemory ? [] : Array(passage.unlocks)
            if passage.credits {
                panels.dismiss()
                hidden=false
                dialogueHidden=false
                stageCredits(from:origin,destination:next,selected:markers)
                return
            }
            engine=next
            // resolve() resets these events for every intermediate stop.
            // Only the actual landing can add a gallery or replay mark.
            if kind != .rewind, !next.finished, !next.awaitingChoice, !next.atWait {
                collectEnteredPictures()
            }
            if !markers.isEmpty { choiceHistory.formUnion(markers); selectionsDirty=true }
            if engine?.finished == true && engine?.cursor.recall != nil { finishRecall(); return }
            openPage(grantPicture:kind != .rewind)
        } catch { report(error) }
    }
    func endSession(_ kind:ConfirmationKind) {
        if kind == .memory && engine?.cursor.recall != nil { finishRecall(); return }
        if kind == .exit {
            // A late title/picker action must never terminate an active story.
            guard engine == nil, panel == nil || panel == .works,
                  !exitCommitted, foreground, !loading, !transferring, !selectFile,
                  !workspacePaused, progress == nil, alert == nil else { return }
            guard onApplicationExit != nil else {
                alert = prefs.subtitles.ui("暂时无法退出，已保留当前画面。请稍后重试。",
                                           "終了処理の準備ができていません。もう一度お試しください。")
                return
            }
            // exit(0) can bypass UIKit lifecycle callbacks. Queue the live position,
            // wait for the journal and finish the archive before destroying any UI.
            guard submitCheckpoint(force:true, current:true), synchronizeReadHistory() else {
                if alert == nil { alert = "未能保存当前进度，已取消退出。请检查设备可用空间后重试。" }
                return
            }
            guard preserveSession() else { return }
            exitCommitted = true
            #if os(iOS)
            watchVoiceStatus(false)
            #endif
            closeStory()
            onApplicationExit?()
            return
        }
        guard completeReturnHome() else { return }
        if kind == .memory { show(.library) }
    }

    @Published private(set) var exitCommitted = false
    var onApplicationExit: (@MainActor () -> Void)?
    @Published private(set) var pageCount = 1
    private var pageTimings: [CaptionTiming] = []
    private var pageLengths: [Int] = [] {
        didSet { if pageLengths.isEmpty { pageTimings = [] } }
    }
    private var seekLastPage = false
    // When captions are hidden, both directions navigate by sentence.
    private var canRewindText: Bool { !dialogueHidden && subpage > 0 }
    var canGoBack: Bool { canRewindText || engine?.trail.isEmpty == false }
    private var checkpoint = UUID()
    private var archivedLive = false
    var canvas: CanvasSpec { index?.story.stageSize ?? .standard }
    var latestPage: Int { slotPages.latestPage }
    var pageNumbers: [Int] { slotPages.pages(current: filePage) }

    func toggleTextLayout() { setTextLayout(margin: !prefs.marginText) }
    func keyDown(_ key:ReaderKey) -> Bool {
        guard engine != nil, acceptsGamepadInput else { return false }
        // Only the standard end card has these three controls. Never pass
        // their positions to the story engine as branching decisions.
        let ending = classic == nil && stopped && engine?.finished == true &&
            engine?.awaitingChoice == false && !workspacePaused && !exitCommitted
        let input = ending ? ShelfInteraction(panel:panel,hidden:hidden,stopped:true,
                                              skipping:false,choiceCount:3) : interaction
        switch input.command(for: key, focus: ending ? keyboardChoice : choiceFocus) {
        case .confirm:
            if ending {
                guard let row=keyboardChoice else { return true }
                clearChoiceFocus()
                switch row {
                case 0: show(.library)
                case 1: show(.history)
                case 2: returnHome()
                default: break
                }
            } else if let row=choiceFocus { consumeChoice(row,from:choicePresentation) }
        case .focus(let row):
            focusChoice(row, byHover: false)
        case .reader(let action):
            applyKey(action)
        case nil:
            return false
        }
        return true
    }
    var acceptsGamepadInput: Bool {
        foreground && !interrupted && !loading && !selectFile && !transferring && alert == nil &&
            progress == nil && !storyCredits && !resumePrompt
    }
    /// Only a mounted, cancellable overlay can claim Back while reading
    /// commands are suspended. Never bypass a picker or system dialog.
    var acceptsModalReturn: Bool {
        foreground && !interrupted && !loading && !selectFile && alert == nil &&
            (progress == nil ? (storyCredits || pendingResumeDecision || transferring) : saveExport != nil)
    }
    private var interaction: ShelfInteraction {
        ShelfInteraction(panel: panel, hidden: hidden, stopped: stopped, skipping: pace == .skip,
                         choiceCount: engine?.choices.count ?? 0)
    }
    /// A new question may legally have the same row numbers. Authenticate the
    /// specific presentation before consuming the tap, including reentrant taps.
    @discardableResult
    func consumeChoice(_ row:Int,from presentation:ChoicePresentation) -> Bool {
        guard presentation == choicePresentation, acceptsGamepadInput, !workspacePaused,
              engine?.awaitingChoice == true, interaction.acceptsChoice(row) else { return false }
        choiceGeneration &+= 1
        clearChoiceFocus()
        advance(row)
        return true
    }
    private func applyKey(_ action: ReaderKey.Action) {
        switch action {
        case .advance: advance()
        case .auto: toggleAutomatic()
        case .oneStop,.heldSkip:
            beginSkip(source:action == .heldSkip ? .control : .singleStep)
            if pace == .skip { keySkip.begin(continuous:action == .heldSkip) }
        case .history: show(.history)
        case .bookmarks: show(.bookmarks)
        case .hide:
            if !stopped && readerFeatures.messageWindowKeys == true { toggleDialogue() }
            else { toggleHidden() }
        case .endSkip: endSkip()
        case .close: closePanel()
        case .scroll(let direction):
            historySingleStep=false
            historyScroll &+= direction
        case .line(let direction):
            historySingleStep=true
            historyScroll &+= direction
        }
    }
    var pointerChoicesEnabled = true {
        didSet { if !pointerChoicesEnabled && choiceByHover { clearChoiceFocus() } }
    }
    func pointToChoice(_ row:Int, active:Bool, page token:UUID) {
        guard token == page else { return }
        if !active {
            if choiceByHover && choiceFocus==row { clearChoiceFocus() }
            return
        }
        guard !hidden, pointerChoicesEnabled, acceptsGamepadInput, interaction.acceptsChoice(row) else { return }
        focusChoice(row, byHover: true)
    }
    private func focusChoice(_ row: Int, byHover: Bool) {
        guard choiceByHover != byHover || choiceFocus != row else { return }
        choiceByHover = byHover
        choiceFocus = row
    }
    private func clearChoiceFocus() {
        choiceByHover=false
        if choiceFocus != nil { choiceFocus=nil }
    }
    func releaseKeyboardSkip() {
        if skipSource == .control && readerFeatures.forceSkipUnread == true {
            endSkip()
        } else { keySkip.release() }
    }
    func restorePlate() { prefs.restorePlate(for:readerFeatures) }

    func setTextLayout(margin: Bool) {
        if pace == .skip { endSkip() }
        defer { if pace == .automatic { schedule() } }
        dialogueHidden = false
        guard prefs.marginText != margin else { return }
        prefs.useMarginText = margin
        pageCount = 1
        subpage = 0
        pageLengths = []
        if engine != nil { updateCheckpoint() }
    }

    func toggleDialogue() {
        guard foreground, !workspacePaused, !stopped else { return }
        if pace == .skip { endSkip() }
        dialogueHidden.toggle()
        if pace == .automatic { schedule() }
    }

    func trackTextPages(_ lengths: [Int], for token: UUID, timings:[CaptionTiming] = []) {
        guard page == token else { return }
        let measured = timings.map(\.count) == lengths ? timings : []
        let changed = pageLengths != lengths || pageTimings != measured
        pageTimings = measured
        pageLengths = lengths
        let pages = max(1,lengths.count)
        if pageCount != pages { pageCount = pages }
        let previous = subpage
        if seekLastPage {
            seekLastPage = false
            subpage = pageCount - 1
        } else if subpage >= pageCount { subpage = pageCount - 1 }
        // A font or language change may remove the visible text page. Give
        // the clamped page its own checkpoint before background autosave.
        if subpage != previous { updateCheckpoint() }
        if changed && pace == .automatic { schedule() }
    }

    func browseText(_ delta: Int) {
        guard foreground, !workspacePaused, canRead, !dialogueHidden else { return }
        if pace == .skip { endSkip() }
        if (0..<pageCount).contains(subpage + delta) {
            detachCaptionClock()
            subpage += delta
            revealNow = true
            updateCheckpoint()
            armAfterTurn()
            if pace == .automatic { schedule() }
        } else if pageCount == 1 { show(.history) }
    }

    private func updateCheckpoint() {
        checkpoint = UUID()
        archivedLive = false
        saveAutomatic(force: false)
    }

    func takeSnapshot() -> Bookmark? {
        guard var item = engine?.snapshot() else { return nil }
        item.checkpoint = checkpoint
        item.galleryVisit = readingMemory ? true : nil
        item.textPage = subpage
        if let clip=authoredInsert, clip.plan.sourceTimed != true || line?.insert != nil {
            item.insertPosition=clip.savePosition
            item.preview=clip.origin.flatMap { index?.line($0.lineID)?.primary(in:prefs.subtitles) } ?? ""
        }
        if item.place?.clean == nil {
            item.place = carriedPlace
            if item.place==nil, let trail=engine?.trail {
                let current=index?.scene(item.cursor.lineID)?.id
                for past in trail.reversed() {
                    guard let id=past.lineID else { continue }
                    if let current, index?.scene(id)?.id != current { break }
                    if let place=index?.line(id)?.place?.clean { item.place=place; break }
                }
            }
        }
        return item
    }


    let isDemo = ProcessInfo.processInfo.arguments.contains("-UITestDemo")
        || ProcessInfo.processInfo.arguments.contains("-UITestDemoHome")
        || ProcessInfo.processInfo.arguments.contains("-ClassicDemo")
    private var prefsKey: String {
        #if targetEnvironment(simulator)
        if let profile = InterfaceDemo.simulatorPaths {
            return "fairies.check." + profile.storage.deletingLastPathComponent().lastPathComponent
        }
        #endif
        return isDemo ? "fairies.demo" : "fairies.preferences.\(index?.story.projectID ?? "global")"
    }
    private lazy var preferencesWriteback: PreferencesWriteback = {
        let sink = PreferencesWriteback()
        sink.sourcesForKey = { [weak self] key in
            guard let self, key == self.prefsKey, let file = self.settingsFile else { return [] }
            return self.readingFile ? file.unresolvedSources : file.sources
        }
        return sink
    }()
    private var sharedScreen: Preferences.SharedScreen?
    var sharesScreen: Bool { sharedScreen != nil }
    private var personalSettings: Preferences { sharedScreen?.localCopy(prefs) ?? prefs }

    private func screenForBook(_ local: Preferences, _ paths: MediaPaths,
                               _ index: StoryIndex) -> Preferences.SharedScreen? {
        guard !isDemo, let list = bundledWorks, let id = paths.bundledID,
              id == index.story.projectID, list.contains(id) else { return nil }
        let defaults = UserDefaults.standard
        let key = Preferences.SharedScreen.key
        let saved = defaults.data(forKey:key)
        guard saved != nil || defaults.object(forKey:key) == nil else { return nil }
        func legacy() -> Preferences? {
            guard let last = lastBundledID, list.contains(last),
                  let data = defaults.data(forKey:"fairies.preferences." + last),
                  let previous = try? ProfileStore.decode(Preferences.self, from:data)
            else { return nil }
            return previous
        }
        return Preferences.SharedScreen(local:local, features:index.readerFeatures, saved:saved,
                                        legacy:legacy()) { defaults.set($0, forKey:key) }
    }
    private var settingsFile: SettingsFile?
    private var readingFile = false
    struct FileRequest {
        let id = UUID()
        let saves: Bool
        let page: UUID
        let sheet: UInt64
        let editor: UInt64
    }
    private(set) var fileRequest: FileRequest?
    @Published private(set) var transferring = false
    @Published private(set) var fileReport: String?

    /// Complete the edit before audition or a panel transition. Continuous
    /// drag events still coalesce on the existing file queue.
    func finishAdjustment() {
        guard !loading, !exitCommitted, !readingFile else { return }
        flushSettings()
    }

    private func flushSettings() {
        preferencesWriteback.flush()
        settingsFile?.flushPending()
    }

    // Results can return after another read or a change back to the same
    // value. Keep the latest settings operation separate from save alerts.
    private var settingsReceipt: UInt64 = 0
    private var explicitRead: ObjectIdentifier?
    private var settingsBanner: Task<Void, Never>?

    // The same message can be reused by other services. A task identifies
    // one presentation, even if the text or the preferences have reverted.
    private func clearSettingsBanner() {
        guard let timer=settingsBanner else { return }
        settingsBanner=nil
        guard noteTask == timer else { return }
        timer.cancel()
        noteTask=nil
        note=nil
    }

    private func showSettingsBanner(_ message:String) {
        guard alert == nil else { clearSettingsBanner(); return }
        guard note == nil || (settingsBanner != nil && settingsBanner == noteTask) else { return }
        showNote(message)
        settingsBanner=noteTask
    }

    private func publishSettings() {
        clearSettingsBanner()
        settingsReceipt &+= 1
        explicitRead = nil
        guard !isDemo, !readingFile, let file = settingsFile else { return }
        let receipt = settingsReceipt
        file.submit(personalSettings) { [weak self, weak file] detail in
            Task { @MainActor [weak self, weak file] in
                guard let self, let file, self.settingsFile === file,
                      self.settingsReceipt == receipt else { return }
                self.showSettingsBanner(detail)
            }
        }
    }

    func readSettings(explicit: Bool = true) {
        guard let file = settingsFile, !loading, progress == nil else { return }
        flushSettings()
        let current = prefs
        let personal = personalSettings
        settingsReceipt &+= 1
        let receipt = settingsReceipt
        // A foreground refresh can replace pending work on the same file,
        // but the user who requested a read must still receive its result.
        let identity = ObjectIdentifier(file)
        let report = explicit || explicitRead == identity
        explicitRead = report ? identity : nil
        Task {
            guard settingsReceipt == receipt else { return }
            defer { if settingsReceipt == receipt { explicitRead = nil } }
            do {
                let local = try await file.open(personal)
                guard settingsReceipt == receipt, settingsFile === file, prefs == current else { return }
                var updated = sharedScreen?.refresh(local) ?? local
                // A foreground transition may have changed the app defaults
                // while the document was being coordinated on a worker.
                updated.refreshLanguage(hasJapanese: index?.hasJapanese ?? true)
                if updated != current {
                    let speechChanged = current.voice != updated.voice ||
                        current.perSpeaker != updated.perSpeaker || current.narrationMode != updated.narrationMode
                    var pendingAutoID: String?
                    if speechChanged, !explicit, !report, panel == nil, !previewing {
                        if playback != nil || audio.streamingLanguage != nil {
                            audio.keepStartedLanguage(onRead:updated)
                        } else if pace == .automatic, audio.speaking, spokenID == line?.id {
                            pendingAutoID = spokenID
                        }
                    }
                    readingFile = true
                    prefs = updated
                    readingFile = false
                    if current.marginText != updated.marginText || current.textSize != updated.textSize ||
                       current.font != updated.font || current.installedFont != updated.installedFont ||
                       current.bold != updated.bold || current.subtitles != updated.subtitles {
                        pageCount = 1
                        subpage = 0
                        pageLengths = []
                    }
                    applyStorySettings()
                    if speechChanged {
                        // A superseded explicit wait may still be queued behind
                        // the old prefetch. Never preserve its obsolete permit.
                        if !audio.speaking {
                            audio.cancelPreload()
                            // The refreshed language retired a pending Auto take.
                            // Preloading future files alone will not start this line.
                            if let pendingAutoID, pace == .automatic, canRead, !audioSuspended,
                               !exitCommitted, entrance == nil, authoredInsert == nil, insertStep == nil,
                               let line, line.id == pendingAutoID, canReplay(line) {
                                play(line)
                                schedule()
                            }
                        }
                        prepareSpeech()
                    }
                    showSettingsBanner("已读取「文件」中的设置")
                } else if report { showSettingsBanner("设置已是最新版本") }
                else { clearSettingsBanner() }
            } catch {
                guard settingsReceipt == receipt, settingsFile === file, prefs == current else { return }
                if report {
                    clearSettingsBanner()
                    if alert == nil { alert = error.localizedDescription }
                } else { showSettingsBanner("设置.json 未生效，请检查文件") }
            }
        }
    }

    func requestSaveImport() {
        guard progress == nil, !isDemo else { return }
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-FilesProof"), let paths = InterfaceDemo.simulatorPaths, let index {
            do {
                let docs = try ProfileDocuments(paths: paths, project: index.story.projectID)
                let files = try FileManager.default.contentsOfDirectory(at: docs.exports, includingPropertiesForKeys: nil)
                if let archive = files.first(where: { $0.pathExtension == "vnsave" }) {
                    transferSaves(source: archive)
                } else { alert = "备份文件未生成" }
            } catch { alert = error.localizedDescription }
            return
        }
        #endif
        beginFilePicker(saves:true)
    }

    private func beginFilePicker(saves: Bool) {
        guard !selectFile else { return }
        fileRequest = FileRequest(saves:saves, page:page, sheet:sheetVisit, editor:editorVisit)
        selectFile = true
    }

    func dismissFilePicker(_ request: FileRequest) {
        guard fileRequest?.id == request.id else { return }
        // The binding may close before the completion is delivered.
        selectFile = false
    }

    func finishFilePicker(_ request: FileRequest, result: Result<URL, Error>) {
        guard let current = fileRequest, current.id == request.id else { return }
        fileRequest = nil
        selectFile = false
        guard current.page == page, current.sheet == sheetVisit, current.editor == editorVisit,
              !workspacePaused, !loading, progress == nil else { return }
        switch result {
        case .success(let url):
            if current.saves { transferSaves(source: url) }
            else if DialogueModelImport.accepts(url) {
                ReaderStorageDestination.importModel(url,page:current.page,sheet:current.sheet).open()
            }
            else { importPack(url) }
        case .failure(let error):
            alert = error.localizedDescription
        }
    }

    @Published private(set) var saveExport:SaveTransfer.ExportRequest?

    func cancelSaveExport(_ request:SaveTransfer.ExportRequest) {
        guard saveExport === request, transferring, progress != nil, acceptsModalReturn,
              request.cancel() else { return }
        saveExport=nil
        let text=prefs.subtitles.ui("正在取消导出","書き出しをキャンセルしています")
        progress=ImportProgress(fraction:0,message:text)
    }

    /// The in-game manager exchanges a complete profile. The separate system
    /// request exports only slots through a document picker.
    func transferSaves(source: URL? = nil) {
        guard progress == nil, !isDemo, let paths, let index else { return }
        saveAutomatic(force: true)
        guard synchronizeReadHistory() else { return }
        holdPace()
        fileReport = nil
        let request = source == nil ? SaveTransfer.ExportRequest() : nil
        saveExport=request
        transferring = true
        progress = ImportProgress(fraction: 0, message: source == nil ? "写入「文件」" : "检查作品和存档")
        Task {
            defer { saveExport=nil; progress = nil; transferring = false; resumeHeldPace() }
            do {
                let result = try await withCheckedThrowingContinuation {
                    (continuation: CheckedContinuation<(String, SaveBank.Library?), Error>) in
                    writer.async {
                        do {
                            let transfer = try SaveTransfer(paths: paths, index: index)
                            if let source {
                                let scoped = source.startAccessingSecurityScopedResource()
                                defer { if scoped { source.stopAccessingSecurityScopedResource() } }
                                let count = try transfer.restore(from: source)
                                let library = transfer.bank.library()
                                continuation.resume(returning: ("已新增 \(count) 个存档", library))
                            } else {
                                let saved = try transfer.export(request:request)
                                continuation.resume(returning: ("已导出至游戏数据／\(transfer.docs.project)／存档／\(saved.lastPathComponent)", nil))
                            }
                        } catch { continuation.resume(throwing: error) }
                    }
                }
                if let history = result.1 {
                    slots = history.slots
                    recentManual = history.recentManual
                    fileMemos = history.memos
                    visited.formUnion(history.visited)
                    seenVariants.formUnion(history.variants)
                    choiceHistory.formUnion(history.choices)
                    filePage = latestPage
                    #if os(iOS)
                    cloudSaves?.request()
                    #endif
                }
                fileReport = result.0
                showNote(source == nil ? "存档已导出" : result.0)
            } catch is SaveTransfer.ExportRequest.Cancelled {
                showNote(prefs.subtitles.ui("已取消导出","書き出しをキャンセルしました"))
            } catch { alert = error.localizedDescription }
        }
    }

    #if os(iOS)
    private var cloudSaves: CloudSaves?
    private var cloudDelivery: CloudSaveDelivery?
    private var pendingCloudArchive: Bookmark?

    /// The directory cancels a pending import on entry. In the rare case
    /// where a tap still reaches its old card, require the refreshed card
    /// before accepting a load, rename, deletion or overwrite.
    private func availableForSlotAction(_ slot:Int) -> Bool {
        guard let cloudDelivery, cloudDelivery.key == slot else { return true }
        cloudDelivery.cancel()
        showNote("此存档正在更新，请核对刷新后的档位再操作")
        return false
    }
    // A remembered cover is not a mounted save bank. Bind only to the live
    // index and journal, and reject a local copy impersonating a bundled work.
    var storageOwner: String? {
        guard let books=bundledWorks, !choosingEdition, !collectionUnavailable,
              let paths, let key=index?.story.projectID, Story.validID(key),
              paths.bundledID == (books.contains(key) ? key : nil),
              journal?.profile.storage == paths.saveArea(for:key).storage else { return nil }
        return key
    }
    var canReviewStorage: Bool {
        !exitCommitted && !choosingEdition && !collectionUnavailable &&
            (bundledWorks == nil || storageOwner != nil) &&
            !isDemo && paths != nil && index != nil && !loading && progress == nil &&
            !transferring && !selectFile && !workspacePaused && !exporting && foreground &&
            !interrupted && alert == nil && !storyCredits &&
            (panel == nil || (classic != nil && panel != .works))
    }

    func beginStorageReview() -> StorageInventory? {
        guard canReviewStorage, let paths, let index else { return nil }
        saveAutomatic(force:true)
        pauseForWorkspaceChange()
        transferring=true
        return StorageInventory(paths:paths,project:index.story.projectID)
    }

    func finishStorageReview() {
        transferring=false
        finishWorkspaceChange(committed:false)
    }

    func localSpeechStorage(clear:Set<SpeechStorageKind> = []) async -> SpeechStorageReport {
        let report=await audio.localSpeechStorage(clear:clear)
        if !clear.isEmpty {
            localReplaySources.removeAll()
            soundingID=nil
            if let paths { audio.configureVoice(paths:paths) }
        }
        return report
    }

    func updateInstalledStorage(_ revised:MediaPaths) {
        guard revised.storage == paths?.storage, revised.installed == paths?.installed else { return }
        paths=revised
    }

    func exportStorageSlots() async throws -> StorageExportCopy {
        guard let paths, let index, let journal, transferring && workspacePaused else {
            throw StorageInventory.Issue.changed
        }
        // The journal can retry an earlier failed write. Never hand a picker
        // a stale snapshot. Do not block the main actor on a large save set.
        try await Task.detached(priority:.userInitiated) { try journal.synchronizeReads() }.value
        return try await withCheckedThrowingContinuation { continuation in
            writer.async {
                continuation.resume(with:Result {
                    try StorageExportCopy(SaveTransfer(paths:paths,index:index))
                })
            }
        }
    }
    @Published private(set) var cloudSyncAvailable = false
    @Published private(set) var cloudSyncEnabled = false
    @Published private(set) var cloudSyncStatus = CloudSaveStatus("请先打开本作的存档目录。")

    var cloudSyncAutomatic: Bool { cloudSyncStatus.automatic }
    var cloudSyncBusy: Bool { cloudSyncStatus.busy }

    func setCloudSyncEnabled(_ enabled: Bool) {
        guard bundledWorks == nil || storageOwner != nil else { return }
        guard !isDemo, foreground, !exitCommitted else { return }
        if !enabled { cloudDelivery?.cancel() }
        cloudSaves?.setEnabled(enabled)
    }
    func setCloudSyncAutomatic(_ enabled: Bool) {
        guard bundledWorks == nil || storageOwner != nil else { return }
        guard !isDemo, foreground, !exitCommitted, cloudSyncEnabled,
              enabled != cloudSyncAutomatic else { return }
        cloudDelivery?.cancel()
        cloudSaves?.setAutomatic(enabled)
    }
    func syncCloudSaves() {
        guard bundledWorks == nil || storageOwner != nil else { return }
        guard !isDemo, foreground, !exitCommitted, cloudSyncEnabled, !cloudSyncBusy else { return }
        cloudSaves?.start(manual:true)
    }

    private func configureCloudSaves(_ story: StoryIndex, paths: MediaPaths) {
        cloudSaves?.stop()
        cloudSaves=nil
        cloudSyncAvailable=false
        cloudSyncEnabled=false
        guard !isDemo else { cloudSyncStatus=CloudSaveStatus("演示模式使用独立本机存档。"); return }
        let service=CloudSaves(paths:paths,index:story,writer:writer,apply:{ [weak self] files,plan,authorize in
            guard let self else { throw CloudSaveLedger.Fault.pending }
            try await self.receiveCloudSlot(files,plan:plan,authorize:authorize)
        },update:{ [weak self] available,enabled,message in
            guard let self else { return }
            if self.cloudSyncAvailable != available { self.cloudSyncAvailable=available }
            if self.cloudSyncEnabled != enabled { self.cloudSyncEnabled=enabled }
            if self.cloudSyncStatus != message { self.cloudSyncStatus=message }
        })
        cloudSaves=service
        if foreground { service.start() } else { service.foreground(false) }
    }

    private func receiveCloudSlot(_ files:CloudSaveLedger.Local, plan:CloudSaveLedger.Plan,
                                  authorize:@escaping @Sendable () throws -> Void) async throws {
        let n=plan.key
        // The worker waits for one transaction at a time, including while a
        // previous account's task is draining on the same checkpoint writer.
        guard let owner=journal, owner.profile.storage == files.storage.root,
              cloudDelivery == nil, n>0, n != recallSlot, slotWrites[n] == nil,
              foreground, !loading, !workspacePaused, !transferring, panel != .bookmarks
        else { throw CloudSaveLedger.Fault.pending }
        let delivery=CloudSaveDelivery(n)
        // Reserve the mirror before awaiting the writer. A restart may
        // otherwise trust an archive that this delivery is about to replace.
        if slots[n]?.automatic == true { archivedLive=false }
        pendingCloudArchive=plan.value
        cloudDelivery=delivery
        defer { if cloudDelivery === delivery { cloudDelivery=nil; pendingCloudArchive=nil } }
        var unfinished: CloudSaveLedger.IncompleteLink?
        do { try await delivery.commit(files,plan:plan,on:writer,authorize:authorize) }
        catch let issue as CloudSaveLedger.IncompleteLink { unfinished=issue }
        // Recovery deduplicates the remote packet. Even if only the link
        // failed, this is the sole notification that the card was replaced.
        if journal === owner, cloudDelivery === delivery, !delivery.superseded {
            objectWillChange.send()
            slotPages.set(plan.value?.shortRecord,at:n)
            updateQuickSlot(n, plan.value)
            if plan.value == nil, recentManual == n {
                recentManual=nil
                let profile=owner.profile
                writer.async { try? SaveBank(profile:profile).markManual(nil) }
            }
        }
        if let unfinished { throw unfinished }
    }
    #endif

    private var journal: ProgressJournal?
    private var profile: MediaPaths? { journal?.profile }
    private let audio = AudioRack()
    let sceneFilmClock = SceneFilmClock()
    var sceneFilmVisible: Bool { entrance?.visibleOverride == nil && pace != .skip && activeFrame.screenColor == nil }
    var sceneFilm: String? {
        guard let engine, !engine.finished, let table = engine.index.story.performance else { return nil }
        return table.movie(engine.cursor.flags)
    }
    var sceneFilmOverlay: FrameSpec {
        guard let engine, let table = engine.index.story.performance else { return FrameSpec(base:nil,art:[]) }
        let source = activeFrame
        // An animation replaces only the backdrop. Timed inserts and the
        // original screen's other planes remain in front of the movie.
        let base = table.baseCount(engine.cursor.flags)
        return FrameSpec(base:nil,art:Array(source.layers.dropFirst(base)))
    }
    var modelMeter: VoiceModelMeter { audio.modelMeter }
    var speechWindow: VoiceWindow { audio.speechWindow }
    private let writer = DispatchQueue(label: "reader.checkpoint", qos: .utility)
    private var autoTask: Task<Void, Never>?
    private var noteTask: Task<Void, Never>?
    // A synchronous checkpoint reports its own failure. Do not resurface an
    // older queued error after its modal warning has already been dismissed.
    private var journalVisit: UInt64 = 0
    private var journalNotice: Task<Void,Never>?

    private func showJournalNotice(_ message:String, visit:UInt64) {
        guard visit == journalVisit, alert == nil else { return }
        // A frame mark and a checkpoint may fail together. Leave the
        // visible warning's expiry intact, even on repeated failed writes.
        if let current=journalNotice, noteTask == current, note == message { return }
        showNote(message)
        journalNotice=noteTask
    }

    private func clearJournalNotice() {
        guard let task=journalNotice else { return }
        journalNotice=nil
        guard noteTask == task else { return }
        task.cancel()
        noteTask=nil
        note=nil
    }

    private var importTask: Task<(MediaPaths, StoryIndex), Error>?
    private var modelImportTask: Task<DialogueModelImport.Receipt, Error>?
    private var importTicket: UUID?
    private var started = false
    // A delayed touch can span the loss *and* restoration of focus with
    // identical page and row IDs. Reject contacts from either earlier phase.
    @Published private var interrupted = false {
        didSet { if oldValue != interrupted { choiceGeneration &+= 1 } }
    }
    @Published private var libraryRecovery: UUID?
    // A failed explicit replay can finish after its first valid playback result.
    private var replayFailureVisible: (@MainActor (Shelf) -> Bool)?
    @Published private var editorRecovery: UInt64?
    @Published private(set) var trialRecovery: UUID?
    private enum ParkedStream { case voice, music, audition }
    @Published private var interruptionAction: (current: @MainActor (Shelf) -> Bool, replaces: ParkedStream?,
                                     run: @MainActor (Shelf) -> Void)?
    // Before play() obtains a ticket, the pending recovery owns the sample.
    private var pendingPreviewActor: String?
    private var recoveryRequest: UUID? {
        didSet {
            pendingPreviewActor = nil
            if interruptionAction != nil { interruptionAction = nil }
            if editorRecovery != nil { editorRecovery = nil }
            if let libraryRecovery, libraryRecovery != recoveryRequest { self.libraryRecovery = nil }
            if let trialRecovery, trialRecovery != recoveryRequest { self.trialRecovery = nil }
        }
    }
    // A queued or muted take still owns the transport. A completed preview
    // label and an unrelated session retry must not keep Stop enabled.
    var canStopLibraryAudition: Bool {
        panel == .music && ((previewing && audio.speaking) || libraryRecovery != nil)
    }
    private var audioFocusRevision: UInt64 = 0 {
        didSet { moveInputBoundary() }
    }
    @Published private(set) var foreground = true {
        didSet {
            if oldValue != foreground {
                choiceGeneration &+= 1
                index?.voiceSources?.visible.reset()
            }
        }
    }
    @Published private(set) var renderer = RendererOptions()
    @Published private(set) var constrained = false

    func updatePerformance() {
        let process = ProcessInfo.processInfo
        let limited = process.isLowPowerModeEnabled || process.thermalState == .serious ||
                      process.thermalState == .critical
        if constrained != limited {
            constrained = limited
            if limited { releaseSpareAudio() }
            else { prepareSpeech() }
        }
    }

    private var resolvingLanguage = false

    // Resolve before the first resumed frame, including when an external
    // document is unavailable. Never write back over edits from Files.
    private func refreshAppLanguage() {
        let japanese = index?.hasJapanese ?? true
        settingsOnEntry?.refreshLanguage(hasJapanese: japanese)
        guard prefs.followsDefaultLanguage || prefs.followsDefaultVoice else { return }
        var updated = prefs
        updated.refreshLanguage(hasJapanese: japanese)
        guard updated != prefs else { return }
        let reroute = updated.voice != prefs.voice
        if reroute, !previewing, panel == nil {
            // A trip to Settings must not restart or discard an in-flight
            // sentence. Its successor and any new preview use the new default.
            audio.keepStartedLanguage(onRead: updated)
        }
        resolvingLanguage = true
        prefs = updated
        resolvingLanguage = false
        if reroute {
            if !audio.speaking { audio.cancelPreload() }
            // On a background return activityChanged schedules this after
            // the previous playback position has been restored.
            if foreground { prepareSpeech() }
        }
    }

    func refreshRenderer() {
        refreshAppLanguage()
        let next = RendererOptions()
        if next != renderer { renderer = next }
        updatePerformance()
    }


    var line: Dialogue? { engine?.current }
    var scene: SceneBook? { engine?.scene }
    var stopped: Bool { entrance == nil && (engine?.finished == true || engine?.awaitingChoice == true) }
    var canRead: Bool { engine != nil && !stopped && panel == nil && !hidden }
    var currentSpeaker: String? { line.map { index?.speechIdentity(for:$0) ?? $0.audioIdentity } }
    var currentVoice: VoiceLanguage {
        guard let line else { return prefs.voice }
        let actor = index?.speechIdentity(for:line) ?? line.audioIdentity
        return playbackLanguage(for:line,actor:actor)
    }

    func resetPreferences() {
        var initial = Preferences.defaults(for:index?.story.theme?.mix,features:readerFeatures).configured(for:readerFeatures)
        initial.refreshLanguage(hasJapanese: index?.hasJapanese ?? true)
        replacePreferences(with: initial)
    }

    var sheetVisit: UInt64 { panels.sheetVisit }
    var editorVisit: UInt64 { panels.editorVisit }
    var editorPath: [ReaderPanels.Editor] { panels.editorPath }

    /// A pushed generic editor does not replace its enclosing sheet. Observe
    /// committed navigation changes, including Back, without inferring a pop
    /// from a view disappearing behind a picker or a child destination.
    func navigateEditors(to path:[ReaderPanels.Editor], root:ReaderPanel, visit:UInt64) {
        var updated=panels
        guard updated.moveEditor(to:path,root:root,visit:visit) else { return }
        let previous=editorPanel
        panels=updated
        if previous == nil {
            settingsOnEntry=prefs
            if !previewing { audio.stopVoice() }
        }
        // A preview belongs to a single visible page, even when both pages
        // use the same speaker panel. The settings snapshot spans all pages.
        stopAudition()
        if editorPanel == nil {
            flushSettings()
            settingsOnEntry=nil
        }
    }

    func revertSettings() {
        guard editorPanel != nil, let settingsOnEntry else { return }
        replacePreferences(with: settingsOnEntry)
    }

    // One assignment keeps the Files document and mixer in sync, including nested
    // dictionaries. Returning to another tab does not change the entry snapshot.
    private func replacePreferences(with next: Preferences) {
        stopAudition()
        guard next != prefs else { return }
        let reshape = next.marginText != prefs.marginText || next.subtitles != prefs.subtitles ||
            next.textSize != prefs.textSize || next.font != prefs.font ||
            next.installedFont != prefs.installedFont || next.bold != prefs.bold
        if reshape {
            pageCount = 1
            subpage = 0
            pageLengths = []
        }
        prefs = next
        flushSettings()
        applyStorySettings()
    }

    func selectTextSpeed(_ level:Int) {
        guard readerFeatures.messageStyle != nil else { return }
        prefs.selectTextSpeed(level)
    }
    func bind<Value>(_ key: WritableKeyPath<Preferences, Value>) -> Binding<Value> {
        let original = prefs[keyPath: key]
        return Binding(get: { [weak owner = index] in
            guard let owner, self.index === owner else { return original }
            return self.prefs[keyPath: key]
        }, set: { [weak owner = index] value in
            guard let owner, self.index === owner, !self.loading, !self.exitCommitted else { return }
            self.prefs[keyPath: key] = value
        })
    }

    var narrationBinding: Binding<NarrationMode> {
        bind(\.narrationMode)
    }

    var narrationChoices: [NarrationMode] {
        NarrationMode.allCases.filter {
            $0 != .ja || index?.japaneseNarrationSample != nil || prefs.narrationMode == .ja
        }
    }

    func speakerBinding(_ speaker: String) -> Binding<VoiceLanguage?> {
        bind(\.perSpeaker[speaker])
    }

    func gainBinding(_ name: String) -> Binding<Double> {
        Binding(get: { [weak owner = index] in
            guard let owner, self.index === owner else { return 1 }
            return self.prefs.gain(for:name)
        }, set: { [weak owner = index] value in
            guard let owner, self.index === owner, !self.loading, !self.exitCommitted,
                  self.prefs.gain(for:name) != value else { return }
            self.prefs.setGain(value,speaker:name)
        })
    }

    func pitchBinding(_ speaker: String, language: VoiceLanguage) -> Binding<Double> {
        Binding(get: { [weak owner = index] in
            guard let owner, self.index === owner else { return 0 }
            return self.prefs.pitch(for: speaker, language: language)
        }, set: { [weak owner = index] value in
            guard let owner, self.index === owner, !self.loading, !self.exitCommitted else { return }
            // The slider's binary step can differ from the saved tenth.
            // An unchanged tick must not publish a new preferences snapshot.
            let stored = (value.clamped(to: -4 ... 4) * 10).rounded() / 10
            guard self.prefs.pitch(for:speaker, language:language) != stored else { return }
            self.prefs.setPitch(value, speaker: speaker, language: language)
        })
    }

    func flagBinding(_ setting: ScriptSetting) -> Binding<Bool> {
        // The same script key can exist in two books. Retire bindings when
        // the index is replaced, including A → B → A and a same-book reload.
        Binding(get: { [weak owner = index] in
            guard let owner, self.index === owner else { return setting.enabled }
            return self.prefs.toggles[setting.flag] ?? setting.enabled
        }, set: { [weak owner = index] enabled in
            guard let owner, self.index === owner, !self.loading, !self.exitCommitted,
                  owner.story.documentSwitches.contains(where:{ $0.flag == setting.flag }),
                  self.prefs.toggles[setting.flag] != enabled else { return }
            self.prefs.toggles[setting.flag] = enabled
            if owner.story.toggles?.contains(where:{ $0.flag == setting.flag }) == true {
                self.applyStorySettings()
            }
        })
    }

    /// Full access changes presentation only. Normal collection continues,
    /// including an image that finishes its entrance during the change.
    func setGalleryUnlocked(_ enabled: Bool) {
        guard hasGalleryMaintenance, enabled != galleryFullyOpen else { return }
        if enabled { choiceHistory.insert(GalleryLedger.fullAccess) }
        else { choiceHistory.remove(GalleryLedger.fullAccess) }
        persistGallerySelections()
    }

    var galleryFullyOpen:Bool { choiceHistory.contains(GalleryLedger.fullAccess) }

    /// Only the second, destructive confirmation can reach this path.
    func resetGalleryRegistrations() {
        guard let controls=index?.story.theme?.controls else { return }
        var marks=index?.recallLedger?.markers ?? []
        if let register=controls.pictureRegister {
            marks.formUnion(register.markers)
        } else if controls.pictureMarks?.isEmpty == false {
            for group in controls.pictures ?? [] {
                for card in group.progress ?? [] {
                    for part in card.groups { marks.insert(part.marker) }
                }
            }
            // A reset is authoritative. Never infer the cleared grants from
            // legacy visited IDs when the same profile is next opened.
            choiceHistory.insert(GalleryLedger.migrated)
        }
        marks.insert(GalleryLedger.fullAccess)
        acceptsPictureGrant=false
        choiceHistory.subtract(marks)
        persistGallerySelections()
    }

    private func persistGallerySelections() {
        guard let journal, !isDemo else { return }
        selectionsDirty = false
        journal.storeSelections(choiceHistory) { [weak self, visit=journalVisit] in
            guard let self, self.journal === journal else { return }
            self.selectionsDirty = true
            self.showJournalNotice("画廊登记未写入，请检查可用空间",visit:visit)
        }
    }

    var hasGalleryMaintenance:Bool {
        guard let controls=index?.story.theme?.controls else { return false }
        return controls.pictureRegister != nil || controls.pictureMarks?.isEmpty == false || hasRecallLedger
    }
    var hasRecallLedger:Bool { index?.recallLedger != nil }
    func isRecallUnlocked(_ item:RecallItem) -> Bool {
        guard let index, let program=index.recalls[item.id] else { return false }
        // A directory route is an independent navigation aid, not an album slot.
        guard program.route == nil, let ledger=index.recallLedger else { return true }
        return ledger.slots[item.id].map { galleryFullyOpen || choiceHistory.contains($0) } == true
    }
    private func collectEnteredPictures() {
        guard !readingMemory, let reader = engine, reader.cursor.recall == nil,
              !reader.enteredPictures.isEmpty || !reader.enteredRecalls.isEmpty else { return }
        let previous = choiceHistory.count
        choiceHistory.formUnion(reader.enteredPictures)
        choiceHistory.formUnion(reader.enteredRecalls)
        if choiceHistory.count != previous { selectionsDirty = true }
    }

    private func recordFrameState(newLine:String?=nil) {
        // Settings may be applied from Files while an entrance is suspended.
        // Only a presented caption can credit its final frame to the gallery.
        guard let engine, !engine.atWait, !stopped, entrance == nil, authoredInsert == nil else { return }
        var variant:String?
        if let record = line?.frameRecord(flags:engine.cursor.flags),
           seenVariants.insert(record).inserted { variant=record }
        guard !isDemo, let journal, newLine != nil || variant != nil else { return }
        journal.displayed(.init(line:newLine,variant:variant)) { [weak self, visit=journalVisit] in
            guard let self, self.journal === journal else { return }
            self.showJournalNotice("自动存档失败，请检查可用空间",visit:visit)
        }
    }

    private func synchronizeReadHistory() -> Bool {
        flushSettings()
        guard !isDemo, let journal else { return true }
        journalVisit &+= 1
        clearJournalNotice()
        do {
            try journal.synchronizeReads()
            return true
        } catch {
            showJournalNotice("自动存档失败，请检查可用空间",visit:journalVisit)
            return false
        }
    }

    private func runtimeFlags(_ settings: [ScriptSetting]?) -> [Int:Int] {
        var result = prefs.initialFlags(settings)
        if let flag = index?.story.performance?.suppressMotionFlag {
            result[flag] = prefs.option(.animations,for:readerFeatures) ? 0 : 1
        }
        return result
    }

    private func applyStorySettings() {
        guard engine != nil else { return }
        engine?.applySettings(runtimeFlags(index?.story.toggles))
        if authoredInsert?.plan.sourceTimed == true {
            refreshActiveInsert()
        } else if let flag = line?.insert?.flag, engine?.cursor.flags[flag] != 1 {
            if authoredInsert != nil { authoredInsert?.skipToEnd() }
            else { cancelInsert() }
        }
        recordFrameState()
        updateCheckpoint()
    }

    private func voiceEnded() {
        let replay = replayFailureVisible
        replayFailureVisible = nil
        soundingID = nil
        guard let failure=audio.voiceFailure else { return }
        if let id=spokenID, panel == nil || panel == .history { localReplaySources[id]=nil }
        playback = nil
        playbackNote = failure
        if replay?(self) ?? (panel == .music) { showPlaybackNotice(failure) }
    }

    func filmPresentation(_ playing: Bool) {
        if playing { audio.stopPanelOutput() }
        else if panel == .chronicle { playPanelMusic(.chronicle) }
        else { restoreScore() }
    }

    #if os(iOS)
    private func watchVoiceStatus(_ active:Bool) {
        guard active && !exitCommitted else { audio.observeVoiceState(nil); return }
        audio.observeVoiceState { [weak self] in
            guard let self, self.foreground, !self.exitCommitted else { return }
            self.objectWillChange.send()
        }
    }
    #endif

    func launch() async {
        guard !started else { return }
        started = true
        #if os(iOS)
        watchVoiceStatus(foreground)
        #endif
        audio.didFinish = { [weak self] in self?.voiceEnded() }
        audio.didChangeLiveActivity = { [weak self] id, playing in
            guard let self, self.audio.speaking, self.spokenID == id else { return }
            if playing, let language=self.audio.streamingLanguage, let index=self.index,
               let sample=index.line(id) {
                self.noteLocalReplay(id,actor:index.speechIdentity(for:sample),language:language)
            }
            self.soundingID = playing ? id : nil
        }
        audio.didRestoreDirect = { [weak self] in
            guard let self, let take = self.playback, take.usedPitchUnit else { return }
            self.playback = AudioRack.Playback(language:take.language, requested:take.requested,
                                               semitones:0, duration:take.duration,
                                               mediaDuration:take.mediaDuration, usedPitchUnit:false, isAI:take.isAI)
            if self.previewing, take.language == take.requested, abs(take.semitones) >= 0.01 {
                self.playbackNote = "当前音频输出暂不支持调音，已使用原调"
            }
        }
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-PhotoProof") {
            InterfaceDemo.counterObserver = { [weak self] visible in
                if self?.counterVisible != visible { self?.counterVisible = visible }
            }
        }
        if ProcessInfo.processInfo.arguments.contains("-VoiceProof") {
            InterfaceDemo.speechObserver = { [weak self] event in
                guard let self else { return }
                if event.contains("@") {
                    self.meteredEvents += 1
                    self.latestMeteredEvent = "#\(self.meteredEvents) " + event
                    self.proofLog += " " + self.latestMeteredEvent
                } else { self.proofLog += " " + event }
            }
        }
        #endif
        refreshRenderer()
        await reload()
        if !isDemo, classic != nil, slots[0] != nil, engine == nil {
            resumePrompt = true
            _ = preserveSession()
        }
    }

    @discardableResult
    func preserveSession() -> Bool {
        if engine?.originalRecall == true { return true }
        guard !isDemo, let profile, !archivedLive else { return true }
        do {
            if slots[0]==nil {
                if try SaveBank(profile:profile).preserveUnrecognizedLive() {
                    showNote("自动进度无法读取，原文件已另行保留")
                }
                return true
            }
            var copy = slots
            // A repeated launch can return an already archived checkpoint.
            // Only a new card changes this session's directory.
            #if os(iOS)
            var reserved = cloudDelivery?.key
            // A rename can keep the full checkpoint. The existing card must
            // independently pass archiveLatest's disk check before reuse.
            if let n=reserved, copy[n]?.automatic == true, let live=copy[0],
               let incoming=pendingCloudArchive, SaveBank.keepsArchive(incoming, for:live) {
                reserved=nil
            }
            #else
            let reserved: Int? = nil
            #endif
            if let number = try SaveBank(profile: profile).archiveLatest(&copy,excluding:reserved,pending:slotWrites),
               slots[number] == nil, let saved = copy[number] {
                setSlot(number, saved)
            }
            archivedLive = true
            return true
        } catch {
            alert = "上次进度尚未另存。请检查本机储存空间后重试。"
            return false
        }
    }

    func chooseResume(_ keep: Bool) {
        guard !keep || slots[0]?.cursor.canContinue == true else { return }
        guard preserveSession() else { return }
        // A failed restore must not consume the startup decision.
        if keep { load(0) }
        else { resumePrompt = false; start() }
    }

    // Selection is always explicit on a fresh launch. An in-game reload
    // can reopen only the identity already owned by the mounted reader.
    @Published private(set) var bundledWorks: BundledWorks?
    @Published private(set) var lastBundledID: String?
    private(set) var bookCovers: [URL:UIImage] = [:]
    @Published private(set) var choosingEdition = false {
        didSet { if oldValue != choosingEdition { moveInputBoundary() } }
    }
    @Published private(set) var collectionUnavailable = false
    var offersWorks: Bool { bundledWorks != nil || paths?.catalog.works.isEmpty == false }

    private func openCollection(_ root: MediaPaths) async throws {
        guard let list = try await Task.detached(priority:.userInitiated, operation:{
            try BundledWorks.load(in:root)
        }).value, list.works.count == 4 else { throw MediaPaths.ContentError.invalid }
        guard let active = index else {
            // Read just four sealed 180 px icons before enabling the buttons.
            let images = await Task.detached(priority:.userInitiated) {
                BookResume.covers(in:list, content:root.packaged)
            }.value
            bookCovers = images.compactMapValues { UIImage(data:$0) }
            let saved = UserDefaults.standard.dictionary(forKey:BookResume.key) as? BookResume.Marker
            lastBundledID = BookResume.highlight(saved, in:list)
            bundledWorks = list
            paths = root
            choosingEdition = true
            finishWorkspaceChange(committed:false)
            loading = false
            return
        }
        guard let mounted = paths else { throw ReaderError.foreignPatch }
        let project = active.story.projectID
        let (ready, story) = try await Task.detached(priority:.userInitiated) {
            try BookResume.reopen(project, mounted:mounted, in:list, from:root)
        }.value
        try await configure(story, paths:ready)
        bundledWorks = list
    }

    func reload() async {
        #if os(iOS)
        guard !transferring, !workspacePaused else { return }
        #endif
        guard progress == nil, !loading || (index == nil && paths == nil) else { return }
        guard synchronizeReadHistory() else { return }
        loading = true
        loadingMessage = nil
        collectionUnavailable = false
        pauseForWorkspaceChange()
        do {
            var selectedPaths = try MediaPaths.application()
            #if targetEnvironment(simulator)
            if let profile = InterfaceDemo.simulatorPaths { selectedPaths = profile }
            if ProcessInfo.processInfo.arguments.contains("-VoiceProof") {
                let root = selectedPaths
                try await Task.detached(priority:.userInitiated) { try InterfaceDemo.prepareSpeechProof(in:root) }.value
            }
            if ProcessInfo.processInfo.arguments.contains("-RenderProof") {
                selectedPaths = try await InterfaceDemo.renderProof()
            }
            #endif
            let paths = selectedPaths
            if index == nil { self.paths = paths }
            #if targetEnvironment(simulator)
            let sampleMode = isDemo || ProcessInfo.processInfo.arguments.contains("-SessionCheck")
            #else
            let sampleMode = isDemo
            #endif
            #if targetEnvironment(simulator)
            let useCollection = !sampleMode && InterfaceDemo.simulatorPaths == nil &&
                !ProcessInfo.processInfo.arguments.contains("-RenderProof") &&
                !ProcessInfo.processInfo.arguments.contains("-VoiceProof")
            #else
            let useCollection = !sampleMode
            #endif
            if useCollection {
                try await openCollection(paths)
                loading = false
                return
            }
            let loaded = try await Task.detached(priority: .userInitiated) {
                if sampleMode { return try InterfaceDemo.sample() }
                return try paths.readStory()
            }.value
            try await configure(loaded, paths: paths)
            if ProcessInfo.processInfo.arguments.contains("-UITestDemo") { start() }
            #if targetEnvironment(simulator)
            if isDemo && classic != nil && ProcessInfo.processInfo.arguments.contains("-ClassicSlots") {
                var sample = try ReaderCore(index: loaded)
                for (number, chapter) in loaded.story.scenes.enumerated() {
                    try sample.start(chapter: chapter.id)
                    setSlot(number + 1, sample.snapshot())
                }
                showSlots(writing: false)
            }
            #endif
        } catch {
            loading = false
            finishWorkspaceChange(committed:false)
            if index == nil {
                loadingMessage = error.localizedDescription
                collectionUnavailable = !isDemo
            }
            else { alert = error.localizedDescription }
            return
        }
        loading = false
    }

    private func readHistory(_ area: MediaPaths) async -> SaveBank.Library? {
        guard !isDemo else { return nil }
        // Submit behind any outstanding writes so activation observes one coherent profile.
        return await withCheckedContinuation { continuation in
            writer.async {
                continuation.resume(returning:SaveBank(profile:area).library())
            }
        }
    }

    // A picker or a failed validation must leave both its caller and its
    // suspended reading state intact. Never resume sound while interrupted.
    private func pauseForWorkspaceChange() {
        fileRequest = nil
        if selectFile { selectFile = false }
        #if os(iOS)
        cloudDelivery?.cancel()
        // A request made in Settings under the old work must not drift
        // to the next selection when the picker closes.
        #endif
        recoveryRequest = nil
        workspacePaused = true
        holdPace()
        suspendEntrance()
        suspendInsert()
        audio.pause()
        // The current line keeps its listener. Queued previews belong to
        // the old workspace and must not run while storage is under review.
        audio.cancelPreload(purge:false)
    }

    private func finishWorkspaceChange(committed:Bool) {
        workspacePaused = false
        if committed {
            abandonReading()
            clearEntrance()
            cancelInsert()
            audio.stopAll()
            captionOnReturn = nil
        }
        guard foreground else { return }
        if interrupted {
            // Foregrounding during the picker could not queue recovery yet.
            // Give a delayed interruption end the same grace as normal resume.
            requestAudioRecovery()
        } else {
            audio.resume()
            if !committed {
                resumeReading()
                prepareSpeech()
            }
        }
    }

    private func configure(_ loaded: StoryIndex, paths: MediaPaths) async throws {
        // Imports use a progress overlay during validation. Hide the old
        // stage before the first await and until the new skin is installed.
        let wasLoading = loading
        loading = true
        defer { loading = wasLoading }
        let saveArea = paths.saveArea(for: isDemo ? "demo" : loaded.story.projectID)
        // Resolve an interrupted import on its writer before reading any
        // summary or replacing the active reader with this profile.
        if !isDemo {
            try await withCheckedThrowingContinuation { (result: CheckedContinuation<Void, Error>) in
                writer.async {
                    result.resume(with: Result { try SaveTransfer.recover(in: saveArea) })
                }
            }
        }
        panels.dismiss()
        settingsOnEntry = nil
        finishWorkspaceChange(committed:true)
        voiceTrial = .idle
        #if os(iOS)
        cloudSaves?.stop()
        #endif
        async let saved = readHistory(saveArea)
        await Compositor.flushAll()
        let warmPointer = UIDevice.current.userInterfaceIdiom == .pad
        let theme = loaded.story.theme
        let prepared = await Task.detached(priority: .userInitiated) { () -> ClassicSkin? in
            guard theme?.style == "original" || theme?.style == "classic" else { return nil }
            let skin = ClassicSkin(theme:theme, media:paths)
            skin.prepareForReading(includePointer:warmPointer)
            return skin
        }.value
        let history = await saved
        let recovered = await Task.detached(priority:.userInitiated) {
            GalleryLedger.recover(loaded,read:history?.visited ?? [],history:history?.variants ?? [],
                                  saved:history?.choices ?? [])
        }.value
        self.paths = paths
        audio.configureMix(loaded.story.theme?.mix)
        audio.configureVoice(paths: paths, changeProject: true)
        resumePrompt = false
        launchSelector = nil
        archivedLive = false
        seenVariants = []
        clearSettingsBanner()
        settingsReceipt &+= 1
        explicitRead=nil
        settingsFile = nil
        fileReport = nil
        if index?.story.projectID != loaded.story.projectID ||
            !(loaded.story.theme?.tracks?.indices.contains(selectedTrack ?? -1) ?? false) {
            selectedTrack = 0
        }
        musicIndex = nil
        musicPaused = false
        localReplaySources.removeAll()
        index = loaded
        prefersAutomatic = !isDemo && UserDefaults.standard.bool(forKey:automaticKey)
        recallReturn = nil
        recallSlot=nil
        recallFocus = nil
        directoryReturn = nil
        recallGroup = nil
        loadingMessage = nil
        engine = nil
        hidden = false
        dialogueHidden = false
        var options = Preferences.defaults(for:theme?.mix,features:loaded.readerFeatures)
        var sources = [Data]()
        if let data = UserDefaults.standard.data(forKey: prefsKey),
           let previous = try? ProfileStore.decode(Preferences.self, from: data) {
            options = previous
            sources = PreferencesWriteback.sources(from:data)
        }
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-VoiceProof") { options.voice = .zh }
        #endif
        options = options.configured(for:loaded.readerFeatures)
        options.sanitize(hasJapanese: loaded.hasJapanese)
        if !isDemo {
            do {
                let docs = try ProfileDocuments(paths: paths, project: loaded.story.projectID,
                                                readerFeatures:loaded.readerFeatures)
                var flags: [Int: Bool] = [:]
                for setting in loaded.story.documentSwitches { flags[setting.flag] = setting.enabled }
                let file = SettingsFile(docs, flags: flags, japanese: loaded.hasJapanese, recovery:sources)
                settingsFile = file
                options = try await file.open(options)
            } catch { showSettingsBanner("设置.json 未载入，沿用上次有效设置") }
        }
        options.refreshLanguage(hasJapanese: loaded.hasJapanese)
        sharedScreen = screenForBook(options, paths, loaded)
        readingFile = true
        prefs = sharedScreen?.applying(to:options) ?? options
        readingFile = false
        if ProcessInfo.processInfo.arguments.contains("-ClassicDemo") || ProcessInfo.processInfo.arguments.contains("-SessionCheck")
            || ProcessInfo.processInfo.arguments.contains("-VoiceProof") {
            #if targetEnvironment(simulator)
            let wantsMovie = ProcessInfo.processInfo.arguments.contains("-MediaDemo")
            let movie = wantsMovie ? try? await InterfaceDemo.movieFixture() : nil
            classic = InterfaceDemo.atlas(movie:movie)
            #else
            classic = ClassicSkin(theme: nil, media: nil)
            #endif
        } else {
            classic = prepared
        }
        journal = ProgressJournal(profile: saveArea, queue: writer)
        visited = history?.visited ?? []
        seenVariants = history?.variants ?? []
        choiceHistory = (history?.choices ?? []).union(recovered)
        selectionsDirty = !recovered.isEmpty
        readingMemory = false
        slots = history?.slots ?? [:]
        recentManual = history?.recentManual
        filePage = history?.page ?? 0
        fileMemos = history?.memos ?? [:]
        #if os(iOS)
        configureCloudSaves(loaded,paths:paths)
        #endif
        creditContinuation=nil
        openingPending = !resumePrompt && classic?.original == true && classic?.canOpen == true
        if !openingPending { titleSound() }
        if let list = bundledWorks {
            // Commit only after the new story, preferences and save area have succeeded.
            let marker = BookResume.marker(paths, project:loaded.story.projectID)
            UserDefaults.standard.set(marker, forKey:BookResume.key)
            lastBundledID = BookResume.highlight(marker, in:list)
            choosingEdition = false
        }
    }

    func endOpening() {
        guard openingPending else { return }
        openingPending=false
        if engine == nil && panel == nil { titleSound() }
    }

    private func titleSound(restoring:Bool = false) {
        guard !isDemo, let key = index?.story.theme?.titleBgm else { return }
        if restoring { audio.restoreScore(key, paths:paths, volume:prefs.musicVolume) }
        else { audio.playScore(key, paths:paths, volume:prefs.musicVolume) }
    }

    func listen(_ number: Int) {
        guard !loading, !workspacePaused else { return }
        if interrupted { requestAudioRecovery(replacing: .music) { $0.listen(number) }; return }
        guard !isDemo, foreground, !interrupted, let tracks = classic?.tracks, tracks.indices.contains(number), let paths else { return }
        selectedTrack = number
        musicIndex = number
        musicPaused = false
        musicReady = false
        audio.playScore(tracks[number], paths:paths, volume: prefs.musicVolume) { [weak self] success in
            guard let self, self.musicIndex == number else { return }
            self.musicReady = success
            if success { self.confirmPlayback(.music) }
            else {
                self.musicIndex = nil
                self.musicPaused = false
                self.showPlaybackNotice("音乐播放失败，请检查音频输出后重试",bus:.music)
            }
        }
    }

    func audition(_ clip:ListeningClip) {
        guard !isDemo, foreground, !workspacePaused, panel == .music, let paths, clip.valid else { return }
        if interrupted {
            requestAudioRecovery(replacing: .audition) { $0.audition(clip) }
            libraryRecovery = recoveryRequest
            return
        }
        stopTrack()
        var options = prefs
        options.speed = 1
        if clip.kind == .effect { options.volume = prefs.effectVolume }
        guard options.volume > 0 else {
            // A silent replacement must not leave the preceding clip audible.
            stopAudition()
            showNote(clip.kind == .effect ? "音效音量为零" : "配音音量为零")
            return
        }
        let independent=index?.story.theme?.mix?.independentChannels == true
        // The original sample uses the same channel here and in settings.
        // A title's mix selects the gain law, never the channel's identity.
        let channel = clip.kind == .sample ? clip.sampleChannel : nil
        let role=(channel ?? 0)>0 ? clip.title : ""
        if let channel, options.effectiveVolume(role,channel:channel,reference:true,independent:independent)==0 {
            stopAudition()
            showNote("当前声道或角色的音量为零")
            return
        }
        previewing = true
        spokenID = "!" + clip.key
        audio.speak(clip.key,paths:paths,speaker:role,preference:.ja,settings:options,channel:channel,
                    originalPitch:true,library:true,effectPreview:clip.kind == .effect,
                    librarySource:clip.librarySource) { [weak self] result in
            guard let self, self.panel == .music, self.spokenID == "!" + clip.key else { return }
            self.soundingID = result != nil && self.audio.speaking ? self.spokenID : nil
            if result == nil { self.showPlaybackNotice("无法播放这段录音") }
        }
    }

    /// The tuning panel uses the game's fixed reference take at its original
    /// speed. It follows actor gain and pitch without consulting the dub cache.
    func previewReference(_ clip: ListeningClip) {
        guard editorPanel != nil else { return }
        cancelVoiceTrial()
        if interrupted { requestAudioRecovery(replacing: .voice) { $0.previewReference(clip) }; return }
        guard !isDemo, foreground, !interrupted, let paths,
              let channel = clip.sampleChannel,
              let bound = index?.channelSamples.first(where: { $0.sampleChannel == channel }),
              bound.key == clip.key else { return }
        let role = channel == 0 ? "" : bound.title
        var options = prefs
        options.speed = 1
        let tag = "!" + bound.key
        playback = nil
        playbackNote = nil
        spokenID = tag
        previewing = true
        audio.speak(bound.key, paths:paths, speaker:role, preference:.ja,
                    settings:options, channel:channel, originalPitch:channel == 0, library:true,
                    librarySource:bound.librarySource) { [weak self] result in
            guard let self, self.previewing, self.spokenID == tag, self.editorPanel != nil else { return }
            self.playback = result
            self.soundingID = result != nil && self.audio.speaking ? tag : nil
            if result != nil {
                self.playbackNote = bound.title + " · 日语样音"
            } else {
                let silent = self.prefs.effectiveVolume(role,channel:channel,reference:true,
                    independent:self.index?.story.theme?.mix?.independentChannels == true) == 0
                self.playbackNote = silent ? "配音音量为零" : "无法播放这段样音"
                self.showPlaybackNotice(self.playbackNote ?? "")
            }
        }
    }

    #if os(iOS)
    var trialTiming: VoiceTrialTiming? { audio.trialTiming }
    var trialStreamed: Bool { audio.trialStreamed }
    #endif

    // Progress and audio-session recovery keep the same trial press.
    // A subsequent explicit action supersedes callbacks from the old button.
    private(set) var trialPress: UInt64 = 0
    func claimTrialPress(_ press: UInt64) -> Bool {
        guard press == trialPress else { return false }
        trialPress &+= 1
        return true
    }

    private(set) var trialTrace = TrialTrace()
    private func reportTrial(_ state: VoiceTrialState) {
        trialTrace.observe(state)
        voiceTrial = state
    }

    /// A live trial must own the audition channel exclusively. Do not let a
    /// pending recovery retry a previously selected clip over the new take.
    func startVoiceTrial() { startVoiceTrial(resuming:nil) }

    private func startVoiceTrial(resuming trace: TrialTrace?) {
        guard !voiceTrial.running, trialRecovery == nil else { return }
        if let trace, trace !== trialTrace { return }
        trialTrace = trace ?? TrialTrace()
        guard editorPanel != nil, foreground, !workspacePaused,
              let paths, progress == nil, !loading else {
            reportTrial(.failed(.playback))
            return
        }
        stopAudition()
        if interrupted {
            // Only an explicit press may recover a missing interruption end.
            // The retry still owns this exact editor visit, never its successor.
            // The waiting label owns this request. Do not redisplay the
            // preceding trial's result or timing if the session refuses it.
            trialTrace.advance(.recovery)
            reportTrial(.idle)
            requestAudioRecovery { [trace=trialTrace] in $0.startVoiceTrial(resuming:trace) }
            trialRecovery = recoveryRequest
            return
        }
        audio.startVoiceTrial(paths:paths,settings:prefs,trace:trialTrace) { [weak self,trace=trialTrace] state in
            guard let self,self.trialTrace === trace else { return }
            switch state {
            case .playing, .streaming(firstSound: _?): self.confirmPlayback()
            default: break
            }
            self.reportTrial(state)
        }
    }

    func cancelVoiceTrial() {
        if trialRecovery != nil {
            recoveryRequest = nil
            reportTrial(.cancelled)
        }
        if voiceTrial.running { audio.cancelVoiceTrial() }
    }

    func stopAudition() {
        cancelVoiceTrial()
        // Stop also revokes a replay waiting for the audio session to return.
        recoveryRequest = nil
        if sampleAuditionActive {
            sampleAuditionActive = false
            audio.stopSettingsAuditions()
        }
        guard previewing else { return }
        audio.cancelPreload(purge:false)
        audio.stopVoice()
        spokenID = nil
        soundingID = nil
        playback = nil
        previewing = false
        playbackNote = nil
    }

    func playSelectedTrack() {
        if musicPaused { pauseTrack() }
        else { listen(selectedTrack ?? 0) }
    }

    func stepTrack(_ direction: Int) {
        guard let tracks = classic?.tracks, !tracks.isEmpty,
              direction == -1 || direction == 1 else { return }
        let rows = index?.story.theme?.sprites ?? [:]
        let origin = selectedTrack ?? 0
        guard tracks.indices.contains(origin) else { return }
        // Original labelled rows keep their own wrap points. Supplementary
        // recordings enter a second cycle only when the player selects one.
        let labelled = tracks.indices.prefix { rows["track" + String($0)] != nil }.count
        let split = labelled == 0 ? tracks.count : labelled
        let range = origin < split ? 0..<split : split..<tracks.count
        listen(range.lowerBound + (origin - range.lowerBound + direction + range.count) % range.count)
    }

    func pauseTrack() {
        guard let musicIndex else { return }
        if musicPaused && interrupted { requestAudioRecovery(replacing: .music) { $0.listen(musicIndex) }; return }
        musicPaused.toggle()
        if musicPaused { recoveryRequest = nil } else { musicReady = false }
        audio.pauseMusic(musicPaused)
    }

    var canStopTrack: Bool {
        musicIndex != nil || (panel == .music && interruptionAction?.replaces == .music &&
                              interruptionAction?.current(self) == true)
    }

    func stopTrack() {
        recoveryRequest = nil
        musicIndex = nil
        musicPaused = false
        musicReady = false
        audio.stopScore()
    }

    /// Launch and master-volume previews share the original voice bus.
    /// They never select a localized take or inherit a character's pitch.
    func playSystemVoice(_ key: String) {
        guard !loading, !workspacePaused else { return }
        cancelVoiceTrial()
        if interrupted && canPreviewReference { requestAudioRecovery(replacing: .voice) { $0.playSystemVoice(key) }; return }
        guard !isDemo, foreground, !interrupted, let theme=index?.story.theme, let paths else { return }
        let fromSettings = canPreviewReference && theme.voicePreview == key
        let fromTitle = engine == nil && panel == nil && !resumePrompt &&
            theme.launchVoices?.contains(key) == true
        guard fromSettings || fromTitle else { return }
        guard prefs.volume > 0 else { stopAudition(); return }
        let tag = "!" + key
        playback = nil
        playbackNote = nil
        spokenID = tag
        previewing = true
        let source = theme.listening?.first { $0.kind == .startup && $0.key == key }?.librarySource ?? .effect
        audio.playSystemVoice(key,paths:paths,settings:prefs,source:source) { [weak self] result in
            guard let self, self.previewing, self.spokenID == tag else { return }
            self.soundingID = result != nil && self.audio.speaking ? tag : nil
            if result == nil && fromSettings { self.showPlaybackNotice("无法播放配音样音") }
        }
    }

    func playTitleEffect(for action: String) {
        guard !exitCommitted, foreground, !interrupted, !isDemo, let theme = index?.story.theme,
              theme.thirdInterface, let key = theme.titleEffect, let paths else { return }
        switch action {
        case "new", "load", "settings", "chapters", "exit", "manual":
            audio.playTitleEffect(key, paths: paths, volume: prefs.effectVolume)
        default: break
        }
    }
    func previewEffect() {
        cancelVoiceTrial()
        if interrupted { requestAudioRecovery { $0.previewEffect() }; return }
        guard foreground,!interrupted,!isDemo,let key=index?.story.theme?.sampleEffect,let paths else { return }
        guard canPreviewReference, prefs.effectVolume > 0 else { return }
        sampleAuditionActive = true
        audio.audition(key,music:false,paths:paths,volume:prefs.effectVolume,
                       started:{ [weak self] in self?.confirmPlayback(.effect) }) { [weak self] active,failed in
            guard let self else { return }
            self.sampleAuditionActive=active
            if failed && self.canPreviewReference {
                self.showPlaybackNotice("音效试听失败，请检查音频输出后重试",bus:.effect)
            }
        }
    }
    func previewMusic() {
        cancelVoiceTrial()
        if interrupted { requestAudioRecovery { $0.previewMusic() }; return }
        guard foreground,!interrupted,!isDemo,let key=index?.story.theme?.titleBgm,let paths else { return }
        guard canPreviewReference, prefs.musicVolume > 0 else { return }
        sampleAuditionActive = true
        audio.audition(key,music:true,paths:paths,volume:prefs.musicVolume,
                       started:{ [weak self] in self?.confirmPlayback(.music) }) { [weak self] active,failed in
            guard let self else { return }
            self.sampleAuditionActive=active
            if failed && self.canPreviewReference {
                self.showPlaybackNotice("音乐试听失败，请检查音频输出后重试",bus:.music)
            }
        }
    }
    private func playPanelMusic(_ item:ReaderPanel) {
        guard !isDemo,let theme=index?.story.theme else { return }
        let track = item == .credits ? theme.creditsBgm :
            (item == .chronicle && staffMenuOpen ? theme.staffMenu?.music : theme.extrasBgm)
        if let track { audio.playScore(track,paths:paths,volume:prefs.musicVolume) }
    }
    private var staffMenuOpen = false
    func setStaffMenuMusic(active:Bool) {
        guard !isDemo, panel == .chronicle, index?.story.theme?.staffMenu != nil,
              staffMenuOpen != active else { return }
        staffMenuOpen = active
        playPanelMusic(.chronicle)
    }
    private func restoreScore() {
        musicIndex = nil
        musicPaused = false
        guard !isDemo else { return }
        if engine == nil { titleSound(restoring:true) }
        else if let stageSound { audio.restoreScore(stageSound.score,paths:paths,volume:prefs.musicVolume) }
        else { audio.restoreScore(line?.bgm, paths:paths, volume: prefs.musicVolume) }
    }

    func filePageChanged(_ value: Int) {
        let destination=value.clamped(to: 0 ... StageLayout.maxPage)
        // A round trip through other pages also retires the previous intent.
        if destination != filePage { slotReadID &+= 1 }
        filePage=destination
        if !isDemo, let profile {
            let number = filePage
            writer.async { try? profile.write(number, to:"file-page") }
        }
    }

    @discardableResult
    func changeMemo(_ value:String, page:Int) -> Bool {
        guard memoWrite==nil else { return false }
        guard let profile, (0...StageLayout.maxPage).contains(page) else { return false }
        var notes=fileMemos
        notes[page]=value.clean.map { String($0.prefix(140)) }
        do {
            if !isDemo { try SaveBank(profile:profile).writeMemos(notes) }
            fileMemos=notes
            haptic()
            return true
        } catch {
            stopPace()
            alert = prefs.subtitles.ui("未能保存本页备注，请检查可用空间后重试。",
                                       "ページメモを保存できません。空き容量を確認してから再試行してください。")
            return false
        }
    }

    func erase(_ slot: Int) {
        guard slotWrites[slot]==nil else { return }
        #if os(iOS)
        guard availableForSlotAction(slot) else { return }
        #endif
        guard (slot > 0 || slot == Self.quickSlot || slot == 0), slots[slot] != nil, let profile else { return }
        do {
            if !isDemo {
                let expected=slots[slot]
                if let journal { try journal.eraseSlot(slot,expected:expected) }
                else {
                    try writer.sync {
                        let bank=SaveBank(profile:profile)
                        try ProgressJournal.checkCard(slot,bank:bank,expected:expected)
                        try bank.erase(slot)
                    }
                }
            }
            setSlot(slot, nil)
            if slot == recentManual {
                recentManual = nil
                if !isDemo {
                    do { try SaveBank(profile:profile).markManual(nil) }
                    catch { showNote(prefs.subtitles.ui("存档已删除，最新标记暂未保存",
                                                        "セーブは削除しましたが、最新マークを保存できませんでした。")) }
                }
            }
            if slot == 0 {
                resumePrompt = false
                archivedLive = false
            }
            haptic()
        } catch {
            stopPace()
            alert = prefs.subtitles.ui("未能删除存档，请检查档位后重试。",
                                       "セーブを削除できません。保存先を確認してから再試行してください。")
        }
    }

    // Reservations are not save cards. They are private to this directory
    // until the serial writer has rechecked the previous card and committed.
    private var slotWrites=[Int:UUID]()
    private var pendingQuick=[Int:Bookmark]()
    private var pendingQuickRead:(id:UUID, current:@MainActor () -> Bool)?
    private var memoWrite:UUID?
    var quickWritePending:Bool { !pendingQuick.isEmpty }
    var pendingQuickID:UUID? { newestPendingQuick.flatMap { slotWrites[$0] } }
    // A decision dialog needs a committed card. A direct read may instead
    // follow the outstanding commit without exposing the previous card.
    var quickReadEnabled:Bool {
        quickWritePending ? !prefs.confirm(.load,quick:true) : latestQuickSlot != nil
    }
    private var newestPendingQuick:Int? { SaveBank.latestQuick(in:pendingQuick) }

    private func retireManualReplies() {
        slotWrites.removeAll()
        pendingQuick.removeAll()
        pendingQuickRead=nil
        memoWrite=nil
    }

    func loadLatestQuick() {
        guard quickReadEnabled else { return }
        slotReadID &+= 1
        guard let n=newestPendingQuick, let id=slotWrites[n] else {
            if let n=latestQuickSlot { load(n) }
            return
        }
        let origin=page, sheet=sheetVisit, editor=editorVisit, boundary=inputChangedAt
        let read=slotReadID
        pendingQuickRead=(id,{ [weak self] in
            guard let self, self.slotReadID==read else { return false }
            return self.foreground && !self.workspacePaused && !self.exitCommitted &&
                self.sheetVisit==sheet && self.page==origin && self.editorVisit==editor &&
                self.inputChangedAt==boundary && self.alert==nil && self.engine?.manualSlotsLocked != true
        })
    }

    func submitSave(_ requested:Int, comment:String?=nil, stayOnPage:Bool=false,
                    finished:@escaping @MainActor (Bool)->Void = { _ in }) {
        guard !isDemo, let journal else {
            finished(save(requested,comment:comment,stayOnPage:stayOnPage))
            return
        }
        let quick=requested==Self.quickSlot
        guard engine?.manualSlotsLocked != true, requested>0 || quick,
              var snapshot=takeSnapshot() else { finished(false); return }
        do {
            #if os(iOS)
            let reserved=cloudDelivery?.key
            #else
            let reserved:Int?=nil
            #endif
            let slot=quick ? try SaveBank(profile:journal.profile).newSlot(in:slots,excluding:reserved,
                                                                          pending:slotWrites) : requested
            if quick {
                let queued=newestPendingQuick.flatMap { pendingQuick[$0] }
                var latest=(queued?.quickOrder ?? 0) > (latestQuickRecord?.quickOrder ?? 0) ? queued : latestQuickRecord
                #if os(iOS)
                // An incoming card already owns its writer turn. Its device
                // clock may be ahead, so reserve a later local ordinal.
                if let incoming=pendingCloudArchive, (incoming.quickOrder ?? 0) > (latest?.quickOrder ?? 0) {
                    latest=incoming
                }
                #endif
                snapshot.quickOrder=try SaveBank.nextQuickOrder(after:latest,now:snapshot.timestamp)
            } else {
                snapshot.label=slots[slot]?.label
                snapshot.comment=Bookmark.normalizedComment(comment ?? slots[slot]?.comment ?? "")
            }
            enqueueCard(.save(snapshot),at:slot,in:journal,quick:quick,stay:stayOnPage,finished:finished)
        } catch {
            manualWriteFailed(renaming:false)
            finished(false)
        }
    }

    func submitRename(_ slot:Int,to label:String,finished:@escaping @MainActor (Bool)->Void) {
        guard !isDemo, let journal else { finished(rename(slot,to:label)); return }
        guard slot>0, slots[slot] != nil else { finished(false); return }
        enqueueCard(.rename(label),at:slot,in:journal,quick:false,stay:true,finished:finished)
    }

    private func manualWriteFailed(renaming:Bool) {
        guard alert==nil else { return }
        stopPace()
        alert = renaming ?
            prefs.subtitles.ui("未能修改存档名称，请检查档位后重试。","セーブ名を変更できません。保存先を確認してから再試行してください。") :
            prefs.subtitles.ui("未能写入存档，请检查档位和可用空间后重试。","セーブできません。保存先を確認してから再試行してください。")
    }

    private func enqueueCard(_ change:ProgressJournal.ManualChange,at slot:Int,in owner:ProgressJournal,
                             quick:Bool,stay:Bool,finished:@escaping @MainActor (Bool)->Void) {
        guard slotWrites[slot]==nil else { finished(false); return }
        #if os(iOS)
        guard availableForSlotAction(slot) else { finished(false); return }
        #endif
        let id=UUID(), origin=page, sheet=sheetVisit, editor=editorVisit, boundary=inputChangedAt
        let expected=slots[slot], read=slotReadID
        slotWrites[slot]=id
        let renaming:Bool
        switch change {
        case .save(let record):
            renaming=false
            if quick {
                objectWillChange.send()
                pendingQuick[slot]=record.shortRecord
            }
        case .rename: renaming=true
        }
        owner.enqueueManual(change,at:slot,expected:expected) { [weak self] receipt in
            guard let self, self.journal === owner, self.slotWrites[slot]==id else { return }
            self.slotWrites[slot]=nil
            let load=self.pendingQuickRead?.id==id ? self.pendingQuickRead?.current : nil
            if load != nil { self.pendingQuickRead=nil }
            if quick {
                self.objectWillChange.send()
                self.pendingQuick[slot]=nil
            }
            let active=self.slotReadID==read && self.page==origin && self.sheetVisit==sheet && self.editorVisit==editor &&
                self.inputChangedAt==boundary && self.foreground && !self.workspacePaused && !self.exitCommitted
            guard let receipt else {
                if active || load?()==true { self.manualWriteFailed(renaming:renaming) }
                finished(false)
                return
            }
            self.setSlot(slot,receipt.record.shortRecord)
            if !renaming { self.recentManual=slot }
            finished(true)
            if let load, load(), let index=self.index {
                self.filePageChanged((slot-1)/StageLayout.perPage)
                self.finishSlotLoad(receipt.record,slot:slot,index:index)
                return
            }
            guard active, self.alert==nil, !quick || self.pendingQuick.isEmpty else { return }
            self.haptic()
            guard !renaming else { return }
            if quick { self.filePageChanged((slot-1)/StageLayout.perPage) }
            if !stay || quick { self.dismissPanels() }
            if receipt.markerSaved { self.showNote(quick ? "已快速存档" : "已写入存档 \(slot)") }
            else { self.showNote("存档已写入，最新标记暂未保存") }
        }
    }

    func submitMemo(_ value:String,page:Int,finished:@escaping @MainActor (Bool)->Void) {
        guard !isDemo, let owner=journal else { finished(changeMemo(value,page:page)); return }
        guard (0...StageLayout.maxPage).contains(page), memoWrite==nil else { finished(false); return }
        let id=UUID()
        memoWrite=id
        var notes=fileMemos
        notes[page]=value.clean.map { String($0.prefix(140)) }
        writer.async { [weak self,notes] in
            let ok=(try? SaveBank(profile:owner.profile).writeMemos(notes)) != nil
            DispatchQueue.main.async {
                guard let self, self.journal === owner, self.memoWrite==id else { return }
                self.memoWrite=nil
                if ok { self.fileMemos=notes }
                if self.foreground && !self.workspacePaused && !self.exitCommitted {
                    if ok { self.haptic() }
                    else if self.alert==nil {
                        self.stopPace()
                        self.alert=self.prefs.subtitles.ui("未能保存本页备注，请检查可用空间后重试。",
                                                        "ページメモを保存できません。空き容量を確認してから再試行してください。")
                    }
                }
                finished(ok)
            }
        }
    }

    /// Only drain the existing writer backlog here. Do not mutate the file
    /// until the editor has rechecked its ticket and its original card.
    func prepareName(_ slot:Int, then ready:@escaping @MainActor @Sendable (Bool) -> Void) {
        guard !isDemo, let journal else { ready(true); return }
        #if os(iOS)
        guard availableForSlotAction(slot) else { ready(false); return }
        #endif
        let origin=page, number=filePage, sheet=sheetVisit, editor=editorVisit
        let visit=journalVisit, boundary=inputChangedAt
        writer.async { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.journal === journal, self.journalVisit == visit,
                      self.page == origin, self.filePage == number, self.sheetVisit == sheet,
                      self.editorVisit == editor, self.inputChangedAt == boundary,
                      self.acceptsGamepadInput, !self.workspacePaused, !self.exitCommitted
                else { ready(false); return }
                ready(true)
            }
        }
    }

    @discardableResult
    func rename(_ slot: Int, to name: String) -> Bool {
        guard slotWrites[slot]==nil else { return false }
        #if os(iOS)
        guard availableForSlotAction(slot) else { return false }
        #endif
        guard let profile, slot > 0, var saved = slots[slot] else { return false }
        do {
            if !isDemo {
                if let journal {
                    let expected=saved
                    saved=try journal.renameSlot(slot, matching:{ SaveBank.sameCard($0,expected) }) {
                        try $0.rename(slot,label:name,matching:expected)
                    }
                }
                else { saved=try SaveBank(profile: profile).rename(slot,label:name,matching:saved) }
            }
            else { saved.label = name.clean }
            setSlot(slot, saved)
            haptic()
            return true
        } catch {
            stopPace()
            alert = prefs.subtitles.ui("未能修改存档名称，请检查档位后重试。",
                                       "セーブ名を変更できません。保存先を確認してから再試行してください。")
            return false
        }
    }

    func showSlots(writing: Bool) {
        guard engine?.manualSlotsLocked != true else { return }
        classicWrite = writing && engine != nil
        show(.bookmarks)
    }

    func selectWork(_ id: String?) {
        guard !isDemo, let paths, acceptsGamepadInput, !exitCommitted, editorPath.isEmpty,
              choosingEdition ? panel == nil : panel == .works else { return }
        let list = bundledWorks
        let internalID = id.flatMap { list?.contains($0) == true ? $0 : nil }
        guard !choosingEdition || internalID != nil else { return }
        if let internalID, paths.bundledID == internalID, index != nil {
            closePanel()
            return
        }
        guard submitCheckpoint(force:true,current:true), synchronizeReadHistory() else { return }
        if panel == .works { closePanel() }
        loading = true
        pauseForWorkspaceChange()
        Task {
            do {
                let (updated, loaded) = try await Task.detached(priority: .userInitiated) {
                    if let internalID, let list { return try list.open(internalID, from:paths) }
                    return try paths.activate(id)
                }.value
                try await configure(loaded, paths: updated)
                loading = false
            } catch {
                loading = false
                finishWorkspaceChange(committed:false)
                alert = error.localizedDescription
            }
        }
    }

    func importPack(_ url: URL) {
        guard !transferring, !workspacePaused, progress == nil, !loading, let paths, !isDemo else { return }
        guard synchronizeReadHistory() else { return }
        pauseForWorkspaceChange()
        let ticket = UUID()
        importTicket = ticket
        progress = ImportProgress(fraction: 0, message: "读取资源包")
        let job = Task.detached(priority: .userInitiated) { [weak self] in
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            return try PackInstaller<SecureDigest>(paths: paths).install(url, cancelled: {
                Task.isCancelled
            }, progress: { status in
                Task { @MainActor [weak self] in
                    if self?.importTicket == ticket { self?.progress = status }
                }
            })
        }
        importTask = job
        Task {
            defer {
                progress = nil
                importTask = nil
                importTicket = nil
            }
            do {
                let (updated, library) = try await job.value
                try await configure(library, paths: updated)
                showNote("已导入 \(library.availableCount) 个章节")
            } catch {
                finishWorkspaceChange(committed:false)
                alert = error.localizedDescription
            }
        }
    }

    func cancelImport() {
        importTask?.cancel()
        modelImportTask?.cancel()
    }

    var modelImportHint:String {
        let detail=EmbeddedSpeech.required ? "资源包 .ffpack　内置中文语音模型" : "资源包 .ffpack　语音模型 .ffmodel"
        return detail + "\n" + audio.localState.importHint
    }

    func importVoiceModel(_ url:URL) {
        cancelVoiceTrial()
        guard progress == nil, !loading, !isDemo else { return }
        guard #available(iOS 18.0, *) else { alert = SpeechWorkshop.Availability.unsupported.importHint; return }
        let ticket = UUID()
        importTicket = ticket
        progress = ImportProgress(fraction:0,message:"读取本机语音模型")
        releaseSpareAudio()
        let job = Task.detached(priority:.utility) { [weak self] in
            try DialogueModelImport.install(url,cancelled:{ Task.isCancelled }) { update in
                Task { @MainActor [weak self] in
                    guard let self, self.importTicket == ticket else { return }
                    self.progress = ImportProgress(fraction:update.fraction,message:update.message)
                }
            }
        }
        modelImportTask = job
        Task {
            defer { progress = nil; modelImportTask = nil; importTicket = nil }
            do {
                let receipt = try await job.value
                if let paths { audio.configureVoice(paths:paths) }
                fileReport = receipt.message
                showNote(receipt.message)
            } catch DialogueModelImport.Failure.cancelled {
                showNote("已取消模型导入")
            } catch { alert = error.localizedDescription }
            prepareSpeech()
        }
    }

    func requestImport() {
        #if targetEnvironment(simulator)
        if let profile = InterfaceDemo.simulatorPaths {
            do { importPack(try InterfaceDemo.simulatorPack(in: profile)) }
            catch { alert = error.localizedDescription }
            return
        }
        #endif
        beginFilePicker(saves:false)
    }

    private func requestCaptionReturn() {
        guard index?.story.theme?.thirdInterface == true, !hidden, !dialogueHidden,
              !stopped, let line=transcriptLine else { return }
        captionOnReturn=(page,line.id)
    }

    func toggleReaderDisplay(_ item:ScriptSetting) {
        guard panel == .menu, engine != nil, entrance == nil, authoredInsert == nil, pace == .manual else { return }
        if ThirdInterface.displayFlags.contains(item.flag) { requestCaptionReturn() }
        flagBinding(item).wrappedValue.toggle()
    }

    /// Skip, hide and direct replay already own their next display/audio
    /// action. Do not start a competing caption when leaving via those keys.
    func closePanelForAction() {
        captionOnReturn=nil
        closePanel()
    }

    private func performCaptionReturn() {
        guard let pending=captionOnReturn else { return }
        captionOnReturn=nil
        guard page==pending.page, canRead, foreground, !interrupted, !dialogueHidden,
              let line=transcriptLine, line.id==pending.id else { return }
        engine?.recordCaptionReturn()
        revealNow=false
        revealUntil=0
        revealPart=nil
        captionRevision &+= 1
        // Rebuild the caption only. The preserved take owns its sample clock,
        // including an in-flight decoder and a cue which has already ended.
    }

    private func parkPanelReading() {
        guard !storyCredits, panelReading == nil else { return }
        panelReading = PanelReading(page:page, spoken:spokenID, live:liveVoiceID,
                                    take:playback, detached:detachedVoice == audio.voiceCycle)
        audio.setReadingSuspended(true)
        voicePageOwner = nil
        playback = nil
        spokenID = nil
        soundingID = nil
    }

    private func returnPanelReading() {
        guard let parked = panelReading else { return }
        panelReading = nil
        guard parked.page == page, audio.readingSuspended else {
            audio.discardSuspendedReading()
            return
        }
        if audio.speaking { audio.stopVoice() }
        let continuing = audio.suspendedSpeaking
        let restored=audio.suspendedPlayback ?? parked.take
        if let restored, restored.isAI, continuing, let index, let id=parked.spoken, let sample=index.line(id) {
            noteLocalReplay(id,actor:index.speechIdentity(for:sample),language:restored.language)
        }
        playback = restored
        spokenID = parked.spoken
        // A direct recording may have finished preparing inside the panel.
        // For a streaming cue only actual renderer activity can hide text.
        liveVoiceID = continuing ? (parked.live ?? (audio.suspendedAudible ? parked.spoken : nil)) : nil
        // Re-attach the transport only after its callbacks have the right cue.
        audio.setReadingSuspended(false)
        detachedVoice = parked.detached && !automaticOnReturn ? audio.voiceCycle : nil
        if !audio.speaking { liveVoiceID = nil }
    }

    private func abandonReading() {
        panelReading = nil
        readingHold = nil
        audio.discardSuspendedReading()
    }

    func show(_ item: ReaderPanel) {
        guard panel != item else { return }
        if item == .bookmarks && engine?.manualSlotsLocked == true { return }
        if engine?.originalRecall == true,
           [.bookmarks,.gallery,.library,.chronicle,.music,.credits,.manage,.works].contains(item) { return }
        let last = panel
        if last == nil { parkPanelReading() }
        // Both entry points open the same tabbed editor and suspend current playback.
        if (item == .settings || item == .speakers) && (last == .menu || last == nil) {
            requestCaptionReturn()
        }
        if item == .library {
            recallGroup = (last == .chronicle && index?.recallGroups.isEmpty == false) ? "" : nil
        }
        panels.open(item)
        if last == nil { holdPace() }
        transition(from:last, to:item)
    }

    func closePanel() {
        if storyCredits { finishStoryCredits(); return }
        guard let last = panel else { return }
        panels.back()
        transition(from:last, to:panel)
    }

    func dismissPanels() {
        if storyCredits { finishStoryCredits(); return }
        guard let last = panel else { return }
        panels.dismiss()
        transition(from:last, to:nil)
    }

    private func transition(from previous:ReaderPanel?, to item:ReaderPanel?) {
        #if os(iOS)
        if item == .bookmarks { cloudDelivery?.cancel() }
        #endif
        defer { prepareSpeech() }
        if item != nil { clearChoiceFocus(); suspendEntrance(); suspendInsert() }
        if item != .chronicle { staffMenuOpen = false }
        let wasEditing = previous == .settings || previous == .speakers ||
            (previous == .menu && settingsOnEntry != nil)
        let isEditing = item == .settings || item == .speakers
        if wasEditing && previous != item { cancelVoiceTrial() }
        if wasEditing && !isEditing { flushSettings() }
        if isEditing && !wasEditing { settingsOnEntry = prefs }
        if !isEditing { settingsOnEntry = nil }
        if previewing || (item != nil && item != .menu && item != .sceneReturn) { audio.stopVoice() }
        if item == .history, !isDemo, engine?.index.story.performance == nil {
            audio.stopSceneEffect(over:0.050)
        }
        previewing = false
        playbackNote = nil
        if previous == .music { musicIndex = nil; musicPaused = false }
        if wasEditing {
            sampleAuditionActive = false
            audio.stopSettingsAuditions()
        }
        if item == .music { stopTrack() }
        else if let item, [.chronicle,.credits].contains(item) { playPanelMusic(item) }
        else if let previous, [.music,.chronicle,.credits,.gallery,.library,.manage,.settings,.speakers].contains(previous),
                item == nil || item == .menu {
            restoreScore()
        }
        if item == nil {
            returnPanelReading()
            performCaptionReturn()
            resumeReading()
        }
    }

    func returnHome() {
        _ = completeReturnHome()
    }

    /// A follow-up route may only open after the archive is durable.
    private func completeReturnHome() -> Bool {
        guard !exitCommitted else { return false }
        if bundledWorks != nil {
            guard !choosingEdition, !loading, !transferring, !workspacePaused,
                  !selectFile, !exporting, progress == nil else { return false }
        }
        guard submitCheckpoint(force:true,current:false), synchronizeReadHistory() else {
            if alert == nil {
                alert = prefs.subtitles.ui("保存失败，已保留当前进度。请检查可用空间并重试。",
                                           "保存できませんでした。空き容量を確認してもう一度お試しください。")
            }
            return false
        }
        guard preserveSession() else { return false }
        closeStory()
        titleSound()
        return true
    }

    private func closeStory() {
        launchSelector=nil
        creditContinuation=nil
        openingPending=false
        abandonReading()
        stopPace()
        clearEntrance()
        cancelInsert()
        audio.stopAll()
        hidden = false
        dialogueHidden = false
        panels.dismiss()
        engine = nil
        recallReturn = nil
        readingMemory = false
        playback = nil
        spokenID = nil
    }

    func cancelLaunchSelection() {
        launchSelector = nil
    }

    func start(_ pc: Int? = nil, separateEntry: Bool = false, launchValue: Int? = nil) {
        guard let index, preserveSession() else { return }
        var flags = runtimeFlags(index.story.toggles)
        if pc == nil && !separateEntry && engine == nil, let spec = index.story.theme?.controls?.launchChoice,
           controlFlags.contains(spec.gate) {
            guard let launchValue else {
                launchSelector = spec
                return
            }
            guard launchSelector != nil, spec.apply(launchValue, unlocked: controlFlags, to:&flags) else { return }
        } else if launchValue != nil { return }
        do {
            var reader = try ReaderCore(index: index)
            try reader.start(at:pc ?? index.firstPC,flags:flags,separateEntry:separateEntry)
            launchSelector = nil
            engine = reader
            creditContinuation=nil
            openingPending=false
            recallReturn = nil
            readingMemory = separateEntry
            collectEnteredPictures()
            openPage(entering:true)
        } catch { report(error) }
    }

    func beginRoute(_ route: ChapterRoute) {
        guard let program = index?.recalls[route.id], program.route != nil else { return }
        beginRecall(program.item)
    }

    func beginRecall(_ item: RecallItem) {
        guard let index, engine?.originalRecall != true, isRecallUnlocked(item), preserveSession() else { return }
        do {
            var replay = try ReaderCore(index:index)
            let inputs = index.recalls[item.id]?.route == nil ? index.story.recallSwitches : (index.story.toggles ?? [])
            try replay.start(recall:item.id,settings:runtimeFlags(inputs))
            if engine?.cursor.recall == nil {
                // A generic menu pushes its directory inside NavigationStack.
                // Replay tears that sheet down. Recreate the missing level in
                // the return route without changing the current reader.
                var parentPanels=panels
                if parentPanels.current == .menu, classic == nil, directoryReturn != nil,
                   index.recalls[item.id]?.route != nil {
                    parentPanels.open(.library)
                }
                recallReturn = RecallReturn(panels:parentPanels,reader:engine,live:slots[0],chapterJump:readingMemory)
            }
            recallFocus = item.id
            recallSlot=nil
            audio.stopAll()
            engine = replay
            readingMemory = true
            openPage(entering:true)
        } catch { report(error) }
    }

    /// Archive the last played page. A replay opened from the menu then
    /// restores the original reading session and its complete panel stack.
    /// A replay resumed from a save can also run without a parent session.
    private func finishRecall() {
        guard let position=engine?.cursor.recall else { return }
        let silentReturn = silentArrival == page
        stopPace()
        let parent=recallReturn
        guard submitCheckpoint(force:true,current:true), synchronizeReadHistory(),
              preserveSession(), restoreRecallParent(parent?.live) else {
            if alert == nil {
                alert = prefs.subtitles.ui("回想进度未能保存，已保留当前画面。请检查可用空间后重试。",
                                           "回想の保存に失敗しました。空き容量を確認してから再試行してください。")
            }
            if engine?.finished == true, let last = engine?.trail.indices.last {
                do {
                    try engine?.rewind(to:last)
                    let slot = engine?.originalRecall == true ? recallSlot : 0
                    let saved = slot.flatMap { slots[$0] }.flatMap { $0.cursor == engine?.cursor ? $0:nil }
                    let archived = archivedLive
                    updateFrame(resumingInsert:saved?.insertPosition,silently:silentReturn)
                    // Returning to the same archived line is not a new visit.
                    if let saved, let id=saved.checkpoint {
                        checkpoint=id
                        archivedLive=archived
                        subpage=max(0,saved.textPage ?? 0)
                    }
                } catch { report(error) }
            }
            return
        }
        clearEntrance()
        cancelInsert()
        recallReturn=nil
        recallSlot=nil
        audio.stopAll()
        playback=nil
        spokenID=nil
        previewing=false
        playbackNote=nil
        hidden=false
        dialogueHidden=false
        panels.dismiss()
        engine=parent?.reader
        readingMemory=parent?.chapterJump ?? false
        recallFocus=position.id
        let program = index?.recalls[position.id]
        recallGroup = program?.route == nil ? (program?.item.group ?? "") : nil
        if let original=parent?.live {
            setSlot(0, original)
            if engine != nil {
                if let index { engine?.applySettings(runtimeFlags(index.story.toggles)) }
                openPage(restoring:original,silently:silentReturn)
                holdPace()
                audio.stopVoice()
                if authoredInsert != nil { suspendInsert() } else { cancelInsert() }
            }
            // The parent's archive may have changed during the replay.
            archivedLive=false
        }
        if let parent { panels.restore(parent.panels) }
        else { panels.open(.chronicle); panels.open(.library) }
        if !silentReturn { playPanelMusic(.chronicle) }
        prepareSpeech()
    }

    /// A catalogue route occupies the live slot. Persist its parent before
    /// releasing the route and its menu stack. Original gallery replays write
    /// only numbered slots, so their main story needs no replacement.
    private func restoreRecallParent(_ original: Bookmark?) -> Bool {
        guard !isDemo, engine?.originalRecall != true, let original else { return true }
        do {
            if let journal { try journal.restoreLive(original) }
            else if let profile { writer.sync {}; try SaveBank(profile:profile).store(original,at:0) }
            else { throw ReaderError.outdated }
            return true
        } catch {
            alert = prefs.subtitles.ui("暂时无法恢复主线存档，已保留回想进度。请检查可用空间后重试。",
                                       "本編のセーブを復元できません。空き容量を確認してから再試行してください。")
            return false
        }
    }

    func beginChapter(_ chapter: SceneBook) {
        guard chapter.included, let pc = index?.entries[chapter.id] else { return }
        start(pc,separateEntry:true)
    }

    private func openPage(restoring save: Bookmark? = nil, entering: Bool = false,
                          grantPicture:Bool=false, silently:Bool=false) {
        skippedScore = nil
        abandonReading()
        stopPace()
        creditContinuation=nil
        openingPending=false
        resumePrompt = false
        panels.dismiss()
        hidden = false
        dialogueHidden = false
        // Restoring a cursor or rewinding its history never re-earns a
        // picture. Keep the decision until a delayed caption really appears.
        acceptsPictureGrant = save == nil && (entering || grantPicture)
        if automaticArmed && !silently && !audioSuspended && !stopped { pace = .automatic }
        updateFrame(entering:entering,resumingInsert:save?.insertPosition,silently:silently)
        subpage = max(0, save?.textPage ?? 0)
        if subpage > 0, pace == .automatic { schedule() }
        if let id = save?.checkpoint { checkpoint = id }
        if let place=save?.place?.clean, line?.place?.clean==nil { carriedPlace=place }
        saveAutomatic(force: true)
    }

    /// Stage only the transition crossing an authored staff roll. During the
    /// interlude autosaves, jump history and the caption remain at the last
    /// visited page. No subsequent voice or ending can become visible early.
    private func startCreditsIfNeeded() throws -> Bool {
        guard let plan=index?.story.theme?.presentation, let origin=engine?.cursor,
              plan.eligible(origin), var next=engine else { return false }
        let selected=try next.next(choice:nil,preferences:prefs,skipping:false)
        guard plan.crosses(origin,next.cursor) else { return false }
        stageCredits(from:origin,destination:next,selected:selected)
        return true
    }

    private func stageCredits(from origin: Cursor, destination next: ReaderCore, selected: [String]) {
        saveAutomatic(force:true)
        creditContinuation=CreditContinuation(origin:origin,destination:next,selected:selected)
        stopPace()
        audio.stopAll()
        show(.credits)
    }

    var cardPlaybackSuspended: Bool { audioSuspended || exporting }
    var cardNeedsRecovery: Bool { interrupted && foreground && !workspacePaused && !exporting }

    /// An explicit Play can release a missing interruption end. Never ask for
    /// the route on a timer or replay a score that the system did not release.
    func retryCardPlayback(then resume: (@MainActor () -> Void)? = nil) {
        guard cardNeedsRecovery else { return }
        requestAudioRecovery { _ in resume?() }
    }

    func fadeStoryCredits(_ tail: CreditFade) {
        guard storyCredits, !cardPlaybackSuspended || !tail.running else { return }
        audio.fadeCredits(tail,volume:prefs.musicVolume)
    }

    func finishStoryCredits() {
        guard panel == .credits, let run=creditContinuation else { return }
        creditContinuation=nil
        panels.back()
        audio.playScore(nil,paths:paths,volume:0)
        guard engine?.cursor == run.origin else { restoreScore(); return }
        if automaticArmed && !audioSuspended { pace = .automatic }
        engine=run.destination
        commitAdvance(from:run.origin,selected:run.selected,save:true)
    }

    /// Only successful physical page changes unlock the saved preference.
    /// A reveal tap, a failed selection or opening the menu is not a turn.
    private func armAfterTurn() {
        guard prefersAutomatic, !audioSuspended, !exitCommitted, pace == .manual else { return }
        activatedWorks.insert(automaticKey)
        pace = .automatic
    }

    private func startFirstTakeIfNeeded() -> Bool {
        guard awaitingFirstTake == page, prefersAutomatic, !automaticArmed,
              canRead, !loading, !exitCommitted, !exporting, !transferring,
              let line else { return false }
        if interrupted {
            let token = page
            requestAudioRecovery { host in
                guard host.page == token else { return }
                _ = host.startFirstTakeIfNeeded()
            }
            return true
        }
        guard !audioSuspended else { return true }
        awaitingFirstTake = nil
        armAfterTurn()
        if canReplay(line) { play(line) }
        schedule()
        return true
    }

    // A manual turn within a spoken line must not let the voice page follower
    // seek the text back. The audio itself and its automatic wait stay intact.
    private func detachCaptionClock() {
        guard pace == .automatic, audio.speaking, !previewing, spokenID == line?.id else { return }
        detachedVoice = audio.voiceCycle
        voicePageOwner = nil
    }

    func advance(_ choice: Int? = nil, byTimer: Bool = false) {
        // A turn dispatched just before deactivation must not move the
        // saved cursor or start another take behind a workspace picker.
        guard foreground, !workspacePaused, !exitCommitted else { return }
        guard !byTimer || (!interrupted && !exporting && pace != .manual) else { return }
        if hidden {
            // A delayed timer or an old choice tap cannot restore or answer this page.
            guard !byTimer, choice == nil, panel == nil else { return }
            hidden=false
            resumeReading()
            return
        }
        if !byTimer && pace == .skip { endSkip(); return }
        if entrance != nil && panel == nil {
            if !byTimer { finishEntrance() }
            return
        }
        if authoredInsert != nil && panel == nil {
            if !byTimer { tapInsert() }
            return
        }
        if !byTimer, choice == nil, startFirstTakeIfNeeded() { return }
        if insertStep != nil && panel == nil {
            cancelInsert()
            if !byTimer { armAfterTurn() }
            schedule()
            return
        }
        guard panel == nil, engine != nil, !(engine?.finished ?? true) else { return }
        if engine?.awaitingChoice == true && choice == nil { return }
        let continuation = choice != nil && engine?.awaitingChoice == true && pendingPace?.page == page
            && foreground && !interrupted ? resumeMode(pendingPace?.mode) : nil
        let resumeAfterChoiceSkip = continuation == .skip && pendingPace?.automaticAfterSkip == true
            && resumeMode(.automatic) != nil
        if !byTimer {
            if choice == nil && !prefs.singleClick && !revealNow && !textConcealed &&
                ProcessInfo.processInfo.systemUptime < revealUntil {
                revealNow=true
                if pace == .automatic { schedule() }
                return
            }
            if pace == .automatic && choice == nil {
                // Retire only this turn. Toggling the transport to manual here
                // also resets a pending narration's automatic wait budget.
                autoTask?.cancel()
                autoTask = nil
                delayOrigin = nil
                automaticRevision &+= 1
            } else { stopPace() }
        }
        if choice == nil && !dialogueHidden && pace != .skip && subpage + 1 < pageCount {
            if !byTimer { detachCaptionClock() }
            subpage += 1
            revealNow=false
            updateCheckpoint()
            if !byTimer { armAfterTurn() }
            schedule()
            return
        }
        do {
            let origin = engine?.cursor
            if choice==nil, try startCreditsIfNeeded() { return }
            let selections = try engine?.next(choice:choice,preferences:prefs,
                                              skipping:pace == .skip || continuation == .skip) ?? []
            // A failed selection must never start a timer or begin skipping.
            if let continuation {
                automaticAfterSkip = resumeAfterChoiceSkip
                pace=continuation
            } else if !byTimer && (choice == nil || resumeMode(.automatic) != nil) {
                armAfterTurn()
            }
            if engine?.skippedWaitStopsEffect == true, !isDemo, let paths, line?.se != "" {
                audio.playEffect("",paths:paths,volume:prefs.effectVolume)
            }
            commitAdvance(from:origin,selected:selections,save:choice != nil)
        } catch { report(error) }
    }

    private func commitAdvance(from origin: Cursor?, selected: [String], save: Bool) {
        collectEnteredPictures()
        if pace == .skip {
            // Stop the outgoing take only after a successful turn. If a
            // restored work was waiting for its first gesture, this counts.
            if audio.speaking { audio.stopVoice() }
            if prefersAutomatic && !automaticArmed {
                activatedWorks.insert(automaticKey)
                automaticAfterSkip = true
            }
            if keySkip.shouldStop || engine?.cancelsSkip == true { leaveSkip() }
        }
        if !readingMemory, let origin, let next=engine?.cursor, let rules=index?.story.theme?.controls?.unlocks {
            for rule in rules where rule.matches(origin,next) {
                if choiceHistory.insert(rule.marker).inserted { selectionsDirty=true }
            }
        }
        if !selected.isEmpty {
            choiceHistory.formUnion(selected)
            selectionsDirty = true
        }
        if let closing=engine?.closingCommand, beginEntrance(from:origin,closing:closing) {
            stopPace()
            saveAutomatic(force:true)
            return
        }
        if engine?.finished == true && engine?.cursor.recall != nil { finishRecall(); return }
        // A question always stops the clock. Button skip may continue only
        // when enabled; physical holds never carry over to the answer.
        let returnsToAuto = engine?.awaitingChoice == true && pace == .skip &&
            automaticAfterSkip && resumeMode(.automatic) != nil
        let continuation = engine?.awaitingChoice == true
            ? (resumeMode(pace) ?? (returnsToAuto ? .automatic : nil)) : nil
        acceptsPictureGrant=true
        updateFrame(from:origin)
        pendingPace = continuation.map { (page:page,mode:$0,automaticAfterSkip:returnsToAuto) }
        saveAutomatic(force:save || stopped)
    }

    func previousPage() {
        guard foreground, !workspacePaused, !hidden else { return }
        guard canGoBack else { return }
        stopPace()
        captionOnReturn=nil
        panels.dismiss()
        if canRewindText { returnPanelReading() }
        if canRewindText {
            subpage -= 1
            revealNow = true
            updateCheckpoint()
            return
        }
        guard let last = engine?.trail.indices.last else { return }
        do {
            try engine?.rewind(to: last)
            let concealed = dialogueHidden
            openPage()
            if concealed { dialogueHidden = true }
            seekLastPage = !stopped
        } catch { report(error) }
    }

    func rewind(_ row: Int) {
        guard foreground, !workspacePaused else { return }
        do {
            try engine?.rewind(to: row)
            openPage()
        } catch { report(error) }
    }

    /// Viewing the picture at an unanswered question cannot restart playback.
    /// Preserve only that same question's already-paused continuation. There
    /// is no deferred mutation for a late photo callback to apply to a new page.
    func pauseForPicture() {
        holdPace()
    }

    func toggleHidden() {
        guard foreground, !workspacePaused, panel == nil, engine != nil else { return }
        pauseForPicture()
        if classic == nil && engine?.finished == true { clearChoiceFocus() }
        if engine?.awaitingChoice == true {
            choiceGeneration &+= 1
            // An unmounted hover target need not issue a leave event. Only
            // explicit keyboard and controller focus can survive a reveal.
            if choiceByHover { clearChoiceFocus() }
        }
        if entrance != nil { finishEntrance() }
        hidden.toggle()
        if hidden { suspendInsert() }
        else { resumeReading() }
    }

    @discardableResult
    func save(_ requested: Int, comment: String? = nil, stayOnPage: Bool = false) -> Bool {
        guard slotWrites[requested]==nil else { return false }
        let quick = requested == Self.quickSlot
        guard engine?.manualSlotsLocked != true, requested > 0 || quick,
              var snapshot = takeSnapshot(), let profile else { return false }
        do {
            #if os(iOS)
            let reserved = cloudDelivery?.key
            #else
            let reserved: Int? = nil
            #endif
            let slot = quick ? try SaveBank(profile:profile).newSlot(in:slots, excluding:reserved,pending:slotWrites) : requested
            #if os(iOS)
            guard availableForSlotAction(slot) else { return false }
            #endif
            if quick {
                snapshot.quickOrder = try SaveBank.nextQuickOrder(after:latestQuickRecord, now:snapshot.timestamp)
            } else {
                snapshot.label = slots[slot]?.label
                snapshot.comment = Bookmark.normalizedComment(comment ?? slots[slot]?.comment ?? "")
            }
            if !isDemo {
                let bank=SaveBank(profile:profile)
                if slots[slot] == nil && bank.occupied(slot) {
                    alert="原存档暂时无法读取，已保留原文件。请改用其他存档位。"
                    return false
                }
                let expected=slots[slot]
                if let journal { try journal.replaceManual(snapshot,at:slot,known:expected != nil,expected:expected) }
                else {
                    try writer.sync {
                        try ProgressJournal.checkCard(slot,bank:bank,expected:expected)
                        try bank.store(snapshot,at:slot)
                    }
                }
            }
            setSlot(slot, isDemo ? snapshot : snapshot.shortRecord)
            var markerSaved = true
            if slot > 0 {
                recentManual=slot
                if !isDemo {
                    do { try SaveBank(profile:profile).markManual(slot) }
                    catch { markerSaved=false }
                }
            }
            if quick { filePageChanged((slot - 1) / StageLayout.perPage) }
            if !stayOnPage || quick { dismissPanels() }
            haptic()
            if markerSaved { showNote(quick ? "已快速存档" : "已写入存档 \(slot)") }
            else { showNote("存档已写入，最新标记暂未保存") }
            return true
        } catch {
            stopPace()
            alert = prefs.subtitles.ui("未能写入存档，请检查档位和可用空间后重试。",
                                       "セーブできません。保存先と空き容量を確認してから再試行してください。")
            return false
        }
    }

    private var slotReadID: UInt64 = 0

    /// Only the current card in the current directory can complete the load.
    func loadFromDirectory(_ slot: Int, whileCurrent: @escaping @MainActor () -> Bool) {
        slotReadID &+= 1
        guard slot > 0, !isDemo, let journal else { load(slot); return }
        guard panel == .bookmarks || panel == .menu, acceptsGamepadInput,
              !exitCommitted, !workspacePaused, engine?.manualSlotsLocked != true,
              let entry=slots[slot], let index, whileCurrent() else { return }
        #if os(iOS)
        guard availableForSlotAction(slot) else { return }
        #endif
        let ticket=slotReadID, visit=journalVisit, boundary=inputChangedAt
        let sheet=sheetVisit, editor=editorVisit, origin=page, number=filePage
        journal.requestSlot(slot) { [weak self] found in
            guard let self, self.slotReadID == ticket, self.journal === journal,
                  self.index === index, self.journalVisit == visit, self.inputChangedAt == boundary,
                  self.sheetVisit == sheet, self.editorVisit == editor, self.page == origin,
                  self.filePage == number, self.acceptsGamepadInput, !self.workspacePaused,
                  !self.exitCommitted, self.engine?.manualSlotsLocked != true, whileCurrent() else { return }
            #if os(iOS)
            guard self.availableForSlotAction(slot) else { return }
            #endif
            guard let save=found else { self.alert = "无法打开这份存档，当前进度已保留。"; return }
            guard let current=self.slots[slot], [current,save].allSatisfy({
                SaveBank.sameCard($0,entry)
            }) else {
                self.alert=self.prefs.subtitles.ui("存档已更新，请核对后再操作。","セーブデータが更新されました。内容を確認してから再度操作してください。")
                return
            }
            self.finishSlotLoad(save, slot:slot, index:index)
        }
    }

    func load(_ slot: Int) {
        #if os(iOS)
        guard availableForSlotAction(slot) else { return }
        #endif
        guard engine?.manualSlotsLocked != true, let entry = slots[slot], let index else { return }
        let save: Bookmark
        if isDemo || slot == 0 { save = entry }
        else if let journal {
            guard let found=journal.readSlot(slot) else {
                alert = "无法打开这份存档，当前进度已保留。"
                return
            }
            save=found
        }
        else if let profile, let found = SaveBank(profile: profile).read(slot) { save = found }
        else { alert = "无法打开这份存档，当前进度已保留。"; return }
        guard SaveBank.sameCard(save,entry) else {
            alert=prefs.subtitles.ui("存档已更新，请核对后再操作。","セーブデータが更新されました。内容を確認してから再度操作してください。")
            return
        }
        finishSlotLoad(save, slot:slot, index:index)
    }

    private func finishSlotLoad(_ save: Bookmark, slot: Int, index: StoryIndex) {
        do {
            var reader = try ReaderCore(index: index)
            try reader.restore(save)
            reader.applySettings(runtimeFlags(index.story.toggles))
            // Validate the destination before changing the archive.
            if slot != 0 && !preserveSession() { return }
            engine = reader
            recallReturn = nil
            recallSlot=nil
            readingMemory = save.galleryVisit == true || reader.cursor.recall != nil || reader.cursor.separateEntry == true
            openPage(restoring: save)
        } catch {
            stopPace()
            alert = prefs.subtitles.ui("这份存档无法恢复，当前进度已保留。",
                                       "このセーブは読み込めません。現在の進行状況は保持されています。")
        }
    }

    private func cancelInsert() {
        insertTask?.cancel()
        insertTask = nil
        if authoredInsert != nil { authoredInsert=nil }
        if insertStep != nil { insertStep = nil }
    }

    private func startInsert(from origin:Cursor?, resuming:Int?) -> Bool {
        guard let index, let engine, let line, !stopped, !engine.atWait,
              let plan=index.insertPlan(for:line), let motion=line.insert,
              prefs.permitsAnimation(motion,for:readerFeatures) else { return false }
        let prior=origin ?? engine.trail.last
        let flags=engine.cursor.flags
        let oldFlags=plan.previousID != nil && plan.previousID==prior?.lineID ? (prior?.flags ?? flags) : flags
        let base=index.insertCanvas(plan,for:line,flags:oldFlags)
        guard let show=InsertPlayback(plan:plan,sequence:motion,origin:prior,base:base,flags:flags,
                                      motion:!prefs.reducedMotion && !UIAccessibility.isReduceMotionEnabled,
                                      resuming:resuming) else { return false }
        if pace == .skip && !canSkipUnread && !index.previouslyRead(line.id,visited:visited) { leaveSkip() }
        if prefs.stopOnTurn { audio.stopVoice() }
        authoredInsert=show
        resumeInsert()
        return true
    }

    private func suspendInsert() {
        guard authoredInsert != nil else { return }
        insertTask?.cancel()
        insertTask=nil
        authoredInsert?.pause(at:ProcessInfo.processInfo.systemUptime)
    }

    /// Keep the pending step while switches are being edited. Closing the
    /// last panel commits the final state, including an off/on round trip.
    private func refreshActiveInsert() {
        suspendInsert()
        guard let clip=authoredInsert, let index, let engine else { return }
        if let row=engine.current, let sequence=row.insert, let plan=index.insertPlan(for:row) {
            let flags=engine.cursor.flags
            let base=index.insertCanvas(plan,for:row,flags:flags)
            if let updated=clip.selecting(sequence,plan:plan,base:base,flags:flags,
                                          at:ProcessInfo.processInfo.systemUptime) {
                authoredInsert=updated
            }
        }
        guard foreground, !interrupted, !hidden, panel==nil else { return }
        // A profile refresh can be part of an in-flight load. Let the
        // owner finish relocating before potentially starting any speech.
        let token=page
        insertTask=Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled, self.page==token else { return }
            self.resumeInsert()
        }
    }

    private func resumeInsert() {
        guard var clip=authoredInsert, !audioSuspended, !hidden, panel==nil else { return }
        insertTask?.cancel()
        insertTask=nil
        if clip.plan.sourceTimed == true, line?.insert==nil { clip.skipToEnd() }
        guard let phase=clip.phase else {
            let origin=clip.origin
            authoredInsert=nil
            // The caption, its entrance transition and any speech are all
            // downstream of the original insert's return instruction.
            if !beginEntrance(from:origin) { presentCaption() }
            updateCheckpoint()
            return
        }
        let now=ProcessInfo.processInfo.systemUptime
        if clip.began==nil {
            clip.resume(at:now)
            authoredInsert=clip
        }
        guard let total=phase.duration(interval:Int(prefs.insertWait),automatic:pace == .automatic,
                                       skipping:pace == .skip) else { return }
        let delay=max(0,total-clip.elapsed(at:now))
        let token=page
        let offset=clip.offset
        insertTask=Task { @MainActor [weak self] in
            do {
                if delay>0 { try await Task.sleep(nanoseconds:UInt64(delay)*1_000_000) }
                guard !Task.isCancelled, let self, self.page==token, self.authoredInsert?.offset==offset,
                      self.panel==nil, self.foreground, !self.hidden, !self.interrupted else { return }
                self.nextInsertPhase()
            } catch { }
        }
    }

    private func nextInsertPhase() {
        guard var clip=authoredInsert else { return }
        let position=clip.savePosition
        clip.increment(at:ProcessInfo.processInfo.systemUptime)
        authoredInsert=clip
        if clip.savePosition != position { updateCheckpoint() }
        resumeInsert()
    }

    private func tapInsert() {
        guard foreground, !interrupted, !hidden, let clip=authoredInsert,
              let phase=clip.phase, phase.acceptsTap(elapsed:clip.elapsed(at:ProcessInfo.processInfo.systemUptime))
        else { return }
        if pace == .skip { endSkip(); return }
        armAfterTurn()
        nextInsertPhase()
    }

    /// A short sequence of original layers. No polling, decoding on the main
    /// queue or frame-count dependence. One tap skips the sequence only.
    private func beginInsert(_ line: Dialogue) {
        guard let insert = line.insert, !prefs.reducedMotion, pace != .skip,
              prefs.permitsAnimation(insert,for:readerFeatures) else { return }
        if let flag = insert.flag, engine?.cursor.flags[flag] != 1 { return }
        let ticket = page
        insertStep = 0
        let stepScale = prefs.insertWait / 1000
        insertTask = Task { @MainActor [weak self] in
            for (i,step) in insert.steps.enumerated() {
                guard !Task.isCancelled, self?.page == ticket else { return }
                if i > 0 { self?.insertStep = i }
                do { try await Task.sleep(nanoseconds:UInt64(Double(step.milliseconds)*stepScale*1_000_000)) }
                catch { return }
            }
            guard !Task.isCancelled, self?.page == ticket else { return }
            self?.insertStep = nil
            self?.insertTask = nil
            self?.schedule()
        }
    }

    func releaseSpareAudio(memoryWarning: Bool = false) {
        audio.cancelPreload(purge:true, memoryWarning:memoryWarning)
    }

    private func prepareSpeech() {
        guard foreground, !interrupted, !workspacePaused, !loading, !isDemo, !constrained, panel == nil, pace != .skip,
              let engine, let paths, !engine.finished, !engine.awaitingChoice else {
            audio.cancelPreload()
            return
        }
        let current = engine.current.flatMap { line -> SpeechCue? in
            let actor = engine.index.speechIdentity(for:line)
            guard actor != NarrationCatalog.actor || prefs.narrationMode != .off,
                  prefs.effectiveVolume(actor,channel:line.voiceChannel,
                                        independent:engine.index.story.theme?.mix?.independentChannels == true) > 0 else { return nil }
            return SpeechCue(line:line, project:engine.index.story.projectID,
                             language:engine.index.playbackLanguage(for:line,actor:actor,prefs:prefs,paths:paths,
                                                                    canProvide:{ self.canSupplyJapanese($0) }),
                             narration:engine.index.narration,
                             roles:engine.index.roles, paths:paths, sources:engine.index.voiceSources,
                             allowSameLineChinese:true, selectedLanguage:prefs.speechLanguage(for:actor))
        }
        let plan=engine.speechRoute(prefs,limit:audio.preloadCount,current:current,
                                    includePredictions:audio.canPredict,paths:paths,
                                    canProvide:{ self.canSupplyJapanese($0) })
        audio.preload(plan,paths:paths)
    }

    private func playCues(_ signals:[StageSoundCursor.Signal]) {
        guard !isDemo, !signals.isEmpty, let paths else { return }
        for signal in signals {
            switch signal.op {
            case .stopbgm: audio.stopScore()
            case .playbgm:
                if pace != .skip { audio.playScore(signal.key,paths:paths,volume:prefs.musicVolume) }
            case .stopse: audio.stopSceneEffect()
            case .playse:
                if pace != .skip { audio.playEffect(signal.key,paths:paths,volume:prefs.effectVolume) }
            }
        }
    }

    private func playCues(through ms:Int) {
        guard var sound=stageSound else { return }
        let step=sound.drain(through:ms)
        stageSound=sound
        playCues(step)
    }

    private func cancelEntranceTask() {
        entranceTask?.cancel()
        entranceTask = nil
    }

    private func suspendEntrance() {
        cancelEntranceTask()
        if entrance != nil, entrance?.pausedAt == nil {
            entrance?.pause(at:ProcessInfo.processInfo.systemUptime)
        }
    }

    private func clearEntrance() {
        cancelEntranceTask()
        stageSound = nil
        if entrance != nil { entrance = nil }
    }

    private func beginEntrance(from origin: Cursor?, closing: StageCommand? = nil) -> Bool {
        guard foreground, !interrupted, panel == nil, let engine else { return false }
        let staged = engine.index.story.performance != nil
        guard staged || (!engine.awaitingChoice && (!engine.finished || closing != nil)),
              staged || pace != .skip else { return false }
        let delay = closing == nil && origin == nil ? engine.recallEntranceDelay : 0
        stageSound = closing == nil && silentArrival != page
            ? engine.transitionSounds(effects:prefs.graphicEffect,delay:delay) : nil
        guard pace != .skip, !prefs.reducedMotion, !UIAccessibility.isReduceMotionEnabled else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        var commands = closing.map { [$0] } ?? engine.transitionCommands
        if delay > 0 {
            commands.insert(StageCommand(kind:.hold,holdMS:delay),at:0)
        }
        guard let sequence = StageSequence(commands,motion:true,allowPulse:now-lastPulse > 1.25,
                                           flags:engine.cursor.flags,graphicEffect:prefs.graphicEffect,
                                           fades:fadesEnabled)
        else { return false }
        if sequence.pulse && sequence.commands.contains(where:{ $0.kind == .flash }) {
            lastPulse = now + Double(sequence.duration)/1000
        }
        let closingReplay = closing != nil && engine.cursor.recall != nil
        let stopMS = closing?.stopScoreMS
        if closingReplay {
            audio.stopVoice()
            audio.stopSceneEffect(over:0.300)
            if stopMS == 0 { audio.playScore(nil,paths:paths,volume:0) }
        } else if prefs.stopOnTurn { audio.stopVoice() }
        let prior: FrameSpec? = sequence.changeAt == 0 ? nil : (origin.map {
            FrameSpec(engine.index.line($0.lineID), flags:$0.flags)
        } ?? FrameSpec(opaque:0))
        entrance = Entrance(sequence:sequence,started:now,previous:prior,
                            change:sequence.changeAt == 0 ? sequence.changes.first : nil,
                            stopMS:stopMS == 0 ? nil : stopMS)
        // Bind the sound commands to this page's absolute visual clock. A
        // malformed duration falls back to the validated caption keys.
        if let stageSound, stageSound.duration != sequence.duration { self.stageSound = nil }
        playCues(through:0)
        resumeEntrance()
        return true
    }

    /// The render clock and the mixer share active time. Suspending a task
    /// freezes both clocks and retains the next unconsumed command.
    private func resumeEntrance() {
        guard !audioSuspended, panel == nil, entranceTask == nil, var current = entrance else { return }
        guard pace != .skip, !prefs.reducedMotion, !UIAccessibility.isReduceMotionEnabled
        else { finishEntrance(); return }
        if !prefs.graphicEffect, current.sequence.commands.contains(where: { $0.kind == .flash || $0.kind == .quake }) {
            let original = current.sequence
            guard let shortened = StageSequence(original.commands, motion:true, allowPulse:false,
                flags:engine?.cursor.flags ?? [:], graphicEffect:false, fades:original.fades)
            else { finishEntrance(); return }
            let elapsed = current.elapsed
            let adjusted = original.withoutEffectTime(elapsed)
            guard adjusted < shortened.duration else { finishEntrance(); return }
            current.started += Double(elapsed - adjusted) / 1000
            current.sequence = shortened
            current.change = shortened.changes.last(where: { $0.at <= adjusted })
            current.stopMS = current.stopMS.map(original.withoutEffectTime)
            stageSound?.removeEffectTime(original.withoutEffectTime)
            playCues(through:adjusted)
            entrance = current
        }
        let sequence = current.sequence
        if current.pausedAt != nil {
            let now=ProcessInfo.processInfo.systemUptime
            current.resume(at:now)
            entrance = current
            if sequence.pulse && sequence.commands.contains(where:{ $0.kind == .flash }) {
                lastPulse = current.started + Double(sequence.duration)/1000
            }
        }
        let now = current.started
        let stopMS = current.stopMS
        let visuals = sequence.deadlines(scoreStop:stopMS)
        let deadlines = stageSound?.deadlines(merging:visuals) ?? visuals
        let ticket = page
        entranceTask = Task { @MainActor [weak self] in
            // Absolute deadlines prevent a slow texture load or a dropped
            // frame from accumulating additional waits across the sequence.
            func sleepUntil(_ ms:Int) async throws {
                let elapsed = ProcessInfo.processInfo.systemUptime - now
                let seconds = max(0,Double(ms)/1000 - elapsed)
                try await Task.sleep(nanoseconds:UInt64(seconds * 1_000_000_000))
            }
            for ms in deadlines {
                do { try await sleepUntil(ms) } catch { return }
                guard !Task.isCancelled, self?.page == ticket, let elapsed = self?.entrance?.elapsed else { return }
                if ms == stopMS {
                    self?.entrance?.stopMS = nil
                    self?.audio.playScore(nil,paths:self?.paths,volume:0)
                }
                self?.playCues(through:max(ms,elapsed))
                guard let index = sequence.changes.firstIndex(where:{ $0.at == ms }) else { continue }
                let change = sequence.changes[index]
                let next = index + 1 < sequence.changes.count ? sequence.changes[index+1].at : sequence.duration
                // Drop obsolete visual states after a delayed MainActor turn.
                if elapsed < next && self?.entrance?.change != change { self?.entrance?.change = change }
            }
            do { try await sleepUntil(sequence.duration) } catch { return }
            guard !Task.isCancelled, self?.page == ticket else { return }
            self?.finishEntrance()
        }
    }

    private func finishEntrance() {
        guard entrance != nil, foreground, !interrupted, panel == nil else { return }
        cancelEntranceTask()
        entrance = nil
        if engine?.finished == true && engine?.cursor.recall != nil {
            stageSound = nil
            finishRecall()
            return
        }
        presentCaption()
    }

    private func updateFrame(from origin: Cursor? = nil, entering: Bool = false,
                             resumingInsert:Int? = nil, silently:Bool=false) {
        defer { prepareSpeech() }
        // A sparse address can outlive the rollback window. Only continue
        // from the actually visited preceding cursor in the same chapter.
        // Opening a chapter or relocating a cursor clears this hint.
        let preceding=origin.flatMap { index?.scene($0.lineID)?.id }
        if let place=line?.place?.clean { carriedPlace=place }
        else if preceding==nil || preceding != index?.scene(line?.id)?.id ||
                  origin != engine?.trail.last { carriedPlace=nil }
        captionOnReturn=nil
        clearEntrance()
        cancelInsert()
        // Keep the source's last write across the edge, even when it is a
        // clear preceded by another sprite with no intervening text stop.
        if origin == nil && !entering || pace == .skip || prefs.reducedMotion ||
            !fadesEnabled || UIAccessibility.isReduceMotionEnabled || !prefs.option(.countdown,for:readerFeatures) {
            indicatorFade = nil
        } else if let event=engine?.indicatorChange {
            indicatorFade = .init(event,at:ProcessInfo.processInfo.systemUptime,rate:prefs.playbackRate)
        } else if origin == nil || indicatorFade?.clearing == true {
            indicatorFade = nil
        }
        seekLastPage = false
        playbackNote = nil
        previewing = false
        clearChoiceFocus()
        page = UUID()
        awaitingFirstTake = nil
        silentArrival = silently ? page : nil
        revealNow = false
        revealUntil = 0
        revealPart = nil
        checkpoint = UUID()
        archivedLive = false
        pageCount = 1
        subpage = 0
        pageLengths = []
        if origin == nil || pace == .skip { needsStageScore = true }
        // The first unread caption owns its entrance. End read-only skip
        // before choosing the transition, without starting the voice early.
        if pace == .skip, !canSkipUnread, !stopped, engine?.atWait != true,
           engine?.index.story.performance == nil, let line, index?.previouslyRead(line.id,visited:visited) != true {
            leaveSkip()
        }
        if origin == nil, engine?.index.story.performance != nil, !isDemo {
            // Starting, relocating, or restoring cannot inherit a previous
            // scene's effect. A checkpoint contains persistent music only.
            audio.stopSceneEffect()
            if entering { audio.stopScore() }
            else if stopped && !silently { audio.playScore(line?.bgm,paths:paths,volume:prefs.musicVolume) }
        }
        if origin != nil || entering || resumingInsert != nil,
           startInsert(from:origin,resuming:resumingInsert) { return }
        if origin != nil || entering, beginEntrance(from:origin) { return }
        presentCaption()
    }

    private func presentCaption() {
        let quiet = silentArrival == page
        let sounds = quiet ? nil : stageSound
        stageSound = nil
        let current = line
        // In a register-driven performance the next visible stop can be a
        // menu or the ending. Its commands still precede the stop.
        if stopped || current == nil {
            if var sound = sounds, sound.registerDriven {
                playCues(sound.drain(through:sound.duration,finishing:true))
            }
        }
        guard let line = current, let paths else {
            audio.stopVoice()
            stopPace()
            return
        }
        if stopped {
            let continuation = engine?.awaitingChoice == true ? pendingPace : nil
            stopPace()
            pendingPace=continuation
            audio.stopVoice()
            return
        }
        if engine?.atWait == true {
            // The following caption is unread. Do not mark the caption as
            // visited, start its audio or unlock any variations early.
            if pace == .skip { leaveSkip() }
            if !isDemo && !quiet {
                audio.playScore(line.bgm, paths:paths, volume:prefs.musicVolume)
                if line.se == "" { audio.playEffect("", paths:paths, volume:prefs.effectVolume) }
            }
            if prefs.stopOnTurn { audio.stopVoice() }
            playback = nil
            spokenID = nil
            schedule()
            return
        }
        if acceptsPictureGrant, !readingMemory, let mark=engine?.pictureMarker,
           !choiceHistory.contains(mark) {
            choiceHistory.insert(mark)
            // A transition may still have been playing when saveAutomatic
            // ran. Never rely on a subsequent line to persist this grant.
            persistGallerySelections()
        }
        acceptsPictureGrant=false
        // An entrance may finish after saveAutomatic has already committed
        // the new cursor. Queue the read mark at the actual display boundary.
        let alreadyVisited = visited.contains(line.id)
        let wasRead = alreadyVisited || index?.previouslyRead(line.id,visited:visited) == true
        if captionWasRead != wasRead { captionWasRead = wasRead }
        if !alreadyVisited { visited.insert(line.id) }
        recordFrameState(newLine:alreadyVisited ? nil:line.id)
        if pace == .skip && !canSkipUnread && !wasRead { leaveSkip() }
        if quiet {
            playback = nil
            spokenID = nil
            soundingID = nil
            if line.insert != nil && index?.insertPlan(for:line) == nil { beginInsert(line) }
            schedule()
            return
        }
        if var sound = sounds, pace != .skip || sound.registerDriven {
            playCues(sound.drain(through:sound.duration,finishing:true))
        }
        if pace != .skip {
            if !isDemo {
                let staged = engine?.index.story.performance != nil
                if sounds?.controlsMusic != true, !staged || needsStageScore {
                    audio.playScore(line.bgm, paths:paths, volume: prefs.musicVolume)
                }
                needsStageScore=false
                if sounds?.controlsEffect != true, !staged {
                    audio.playEffect(line.captionEffect, paths:paths, volume: prefs.effectVolume)
                }
            }
            if prefersAutomatic && !automaticArmed && !isDemo {
                // Keep the cursor on the displayed line. Only the first
                // reading gesture may start its voice and the auto timer.
                awaitingFirstTake = page
                audio.stopVoice()
                playback = nil
                spokenID = nil
                soundingID = nil
            } else if canReplay(line) {
                play(line)
            } else if prefs.stopOnTurn || !audio.speaking {
                // A silent caption can end a take, but never becomes the
                // identity of a take. History replay still uses its own line.
                if prefs.stopOnTurn { audio.stopVoice() }
                playback = nil
                spokenID = nil
                soundingID = nil
            }
            if line.insert != nil && index?.insertPlan(for:line) == nil { beginInsert(line) }
        } else {
            needsStageScore=true
            if !isDemo, engine?.index.story.performance == nil {
                skippedScore = SkippedScore(key: line.bgm)
                if line.captionEffect == "" {
                    audio.playEffect("",paths:paths,volume:prefs.effectVolume)
                }
            }
            skippedCaption = SkippedCaption(page:page,needsScore:skippedScore == nil)
            if audio.speaking { audio.stopVoice() }
            playback = nil
            spokenID = nil
        }
        schedule()
    }

    private func canSupplyJapanese(_ permit: SpeechPermit) -> Bool {
        guard !isDemo else { return false }
        if !constrained {
            switch audio.localState {
            case .ready, .checking, .detected: return true
            default: break
            }
        }
        return audio.mayReplay(permit)
    }

    private func playbackLanguage(for sample: Dialogue, actor: String) -> VoiceLanguage {
        index?.playbackLanguage(for:sample,actor:actor,prefs:prefs,paths:paths,
                                canProvide:{ self.canSupplyJapanese($0) }) ?? prefs.speechLanguage(for:actor)
    }

    /// Explicit language buttons pass their own language directly. The
    /// automatic audition follows the current sentence, then the work sample.
    func tuningLanguage(for actor: String) -> VoiceLanguage {
        guard actor == NarrationCatalog.actor, let index else { return prefs.speechLanguage(for:actor) }
        if let line, index.speechIdentity(for:line) == actor {
            return playbackLanguage(for:line,actor:actor)
        }
        if let sample=index.line(index.japaneseNarrationSample) {
            return playbackLanguage(for:sample,actor:actor)
        }
        return index.narrationLanguage(in:prefs)
    }

    /// Original voices and imported narration do not depend on model availability.
    func canReplay(_ line: Dialogue?) -> Bool {
        guard let line else { return false }
        if line.voice?.clean != nil { return true }
        if prefs.narrationMode == .off, NarrationKind.classify(line) == .prose { return false }
        let identity = index?.speechIdentity(for:line) ?? line.audioIdentity
        return canNarrate(line, language:playbackLanguage(for:line,actor:identity))
    }

    // Resolve the selected recording at the action boundary. Keep filesystem
    // checks out of view updates and the ordinary reading path.
    private func canReplayNow(_ line: Dialogue) -> Bool {
        if isDemo { return canReplay(line) }
        guard let paths else { return false }
        let actor = index?.speechIdentity(for:line) ?? line.audioIdentity
        let language = playbackLanguage(for:line,actor:actor)
        guard line.voice?.clean != nil else {
            if prefs.narrationMode == .off, NarrationKind.classify(line) == .prose { return false }
            return canNarrate(line, language:language, checkingRecording:true)
        }
        let state = audio.localState
        let generate = !constrained && (state == .ready || state == .detected || state == .checking)
        return index?.canReplayOriginal(line,language:language,paths:paths,generate:generate,
                                         cached:audio.replayCacheCheck()) == true
    }

    private func reportMissingReplay() {
        showPlaybackNotice(paths == nil ? "语音目录尚未就绪" : "本句没有可播放的语音文件")
    }

    var historyReplayNotice: String? {
        guard let pending = playbackNotice, pending.bus == .voice, pending.timer == noteTask else { return nil }
        return note
    }

    private func canNarrate(_ line: Dialogue, language: VoiceLanguage, checkingRecording: Bool = false,
                            missingTuningTake: String? = nil, allowSameLineChinese:Bool = true) -> Bool {
        guard line.voice == nil, let index, let paths else { return false }
        func available(_ known:String) -> Bool { present(known,language:language) }
        func present(_ known:String, language:VoiceLanguage) -> Bool {
            if known == missingTuningTake { return false }
            if foreground, !loading, paths.installed.isEmpty, paths.usesFolder,
               let sources=index.voiceSources, sources.reusable(known,in:paths) {
                // The tuning panel has its own first-click check. Let a live
                // replay override any queued result for the same language.
                if editorPanel != nil && !checkingRecording { return true }
                let present = checkingRecording ? paths.voiceClip(known,language:language) != nil : nil
                return sources.visible.presence(known,language:language,paths:paths,actual:present) {
                    [weak self, weak probe=sources.visible] in
                    guard let self, let probe, self.foreground, self.index?.voiceSources?.visible === probe else { return }
                    self.objectWillChange.send()
                }
            }
            if !checkingRecording, let present=index.voiceSources?.presence(of:known,language:language,in:paths) { return present }
            return paths.voiceClip(known,language:language) != nil
        }
        if let take=index.roles.designed(for:line,project:index.story.projectID,language:language),
           available(take) { return true }
        if language == .ja, let pair=index.roles.japanesePair(for:line,project:index.story.projectID) {
            // The archive can gain a take between scans. Recheck precisely
            // at tap time, even if no donor or model is installed.
            if checkingRecording, paths.voiceClip(pair.target,language:.ja) != nil { return true }
            if allowSameLineChinese, present(pair.chinese,language:.zh) { return true }
        }
        let permit: SpeechPermit?
        var deferredTake: String?
        if let binding = index.narration.binding(for:line, in:index.story.projectID,
                                                 language:language, available:available) {
            guard prefs.narrationMode != .off else { return false }
            if binding.recorded { return true }
            // A stale negative hint, or an incomplete directory enumeration,
            // must not mask a valid same-line file when Core ML is unavailable.
            if binding.take != missingTuningTake { deferredTake = binding.take }
            permit = binding.permit
        } else {
            guard let role = index.roles.binding(for:line, project:index.story.projectID, language:language),
                  role.permit.actor == index.speechIdentity(for:line), role.permit.id == line.id
            else { return false }
            if checkingRecording {
                // At the action boundary the real take wins even if its donor is gone.
                if paths.voiceClip(role.permit.take,language:language) != nil { return true }
                guard paths.hasRoleReference(role.reference) else { return false }
            } else {
                // History and tuning redraws need the file only when live speech is unavailable.
                deferredTake = role.permit.take
            }
            permit = role.permit
        }
        // Secondary-language playback is always a recording, even if
        // the local model becomes ready during a history search.
        if allowSameLineChinese, prefs.speechLanguage(for:index.speechIdentity(for:line)) != language {
            return deferredTake.map { paths.voiceClip($0,language:language) != nil } == true
        }
        if !isDemo && !constrained {
            switch audio.localState {
            case .ready, .checking, .detected: return true
            default: break
            }
        }
        if let deferredTake, paths.voiceClip(deferredTake,language:language) != nil { return true }
        guard !isDemo, let permit, audio.mayReplay(permit) else { return false }
        guard checkingRecording else { return true }
        guard let cue = SpeechCue(line:line, project:index.story.projectID, language:language,
                                  narration:index.narration, roles:index.roles, paths:paths) else { return false }
        return audio.replayCacheCheck()(cue,paths)
    }

    func canPreview(_ sample: Dialogue?, language: VoiceLanguage, missingTuningTake: String? = nil) -> Bool {
        guard let sample else { return false }
        guard let key=sample.voice, key.clean != nil else {
            return canNarrate(sample, language:language, missingTuningTake:missingTuningTake, allowSameLineChinese:false)
        }
        return paths?.voiceClip(key,language:language) != nil
    }

    /// A tuning button may select a different line from the default sample.
    /// Keep the caption attached to the ticket through preparation and fallback.
    func previewCaption(for speaker: String) -> (id:String, text:String)? {
        if previewing, let index, let requestedPreviewLanguage, let actual = index.line(spokenID),
           index.speechIdentity(for:actual) == speaker {
            let selected = playback?.language ?? requestedPreviewLanguage
            return (actual.id, actual.primary(in:selected == .ja ? .ja : .zh))
        }
        let selected = tuningLanguage(for:speaker)
        guard let sample = previewLine(for:speaker, language:selected) else { return nil }
        return (sample.id, sample.primary(in:selected == .ja ? .ja : .zh))
    }

    func previewLine(for speaker: String, language: VoiceLanguage? = nil) -> Dialogue? {
        if speaker == NarrationCatalog.actor {
            let target = language ?? tuningLanguage(for:speaker)
            if let line, index?.speechIdentity(for:line) == speaker,
               canNarrate(line, language:target) { return line }
            return index?.line(target == .ja ? index?.japaneseNarrationSample : index?.samples[speaker])
        }
        let target = language ?? prefs.speechLanguage(for:speaker)
        if target == .zh {
            if let line, line.audioIdentity == speaker, let key = line.voice,
               index?.chineseClips.contains(key) == true { return line }
            if let line, line.audioIdentity == speaker, let index,
               index.roles.designed(for:line,project:index.story.projectID,language:.zh) != nil { return line }
            if let dubbed = index?.line(index?.chineseSamples[speaker]) { return dubbed }
        }
        if let line, line.audioIdentity == speaker, line.voice != nil { return line }
        if target == .ja, let index, let sample = index.designedJapaneseSamples[speaker] {
            if let line, line.audioIdentity == speaker,
               index.roles.designed(for:line,project:index.story.projectID,language:.ja) != nil { return line }
            if let authored = index.line(index.samples[speaker]), authored.voice != nil { return authored }
            if let recorded = index.line(sample) { return recorded }
        }
        // A drag can redraw both language previews for every tick.
        // Stop at the newest matching take instead of copying the full history.
        if let trail = engine?.trail {
            for row in trail.reversed() where row.atWait != true {
                if let read = index?.line(row.lineID), read.audioIdentity == speaker, read.voice != nil {
                    return read
                }
            }
        }
        return index?.line(index?.samples[speaker])
    }

    func play(_ sample: Dialogue, preferred: VoiceLanguage? = nil, originalPitch: Bool = false,
              reportReplay: Bool = false) {
        guard foreground, !workspacePaused, !loading else { return }
        if interrupted && editorPanel != nil {
            requestAudioRecovery(replacing: .voice) { $0.play(sample, preferred:preferred, originalPitch:originalPitch,
                                            reportReplay:reportReplay) }
            pendingPreviewActor = index?.speechIdentity(for:sample) ?? sample.audioIdentity
            return
        }
        guard let paths else {
            if reportReplay || panel != nil {
                playbackNote = "语音目录尚未就绪"
                if panel == nil { showNote("语音目录尚未就绪") }
            }
            return
        }
        let actor = index?.speechIdentity(for:sample) ?? sample.audioIdentity
        let requested = preferred ?? playbackLanguage(for:sample,actor:actor)
        let forHistory = preferred == nil && (panel == nil || panel == .history)
        if forHistory { localReplaySources[sample.id]=nil }
        requestedPreviewLanguage = panel == nil ? nil : requested
        replayFailureVisible = nil
        playback = nil
        spokenID = sample.id
        previewing = panel != nil
        playbackNote = nil
        let cue = index.flatMap { SpeechCue(line:sample, project:$0.story.projectID, language:requested,
                                           narration:$0.narration, roles:$0.roles, paths:paths,
                                           allowSameLineChinese:preferred == nil,
                                           selectedLanguage:preferred ?? prefs.speechLanguage(for:actor)) }
        let hint = sample.voice == nil ? index?.voiceSources?.visible : nil
        // Constructing a narration cue just checked this exact recording.
        // Reuse the result before queued UI probes start on the next turn.
        if let cue, cue.isNarration {
            hint?.settle(cue.take,language:requested,paths:paths,present:cue.permit == nil)
        }
        if panel != nil, !isDemo, !constrained, foreground, !interrupted,
           let cue, !cue.requiresSynthesis, cue.permit != nil,
           prefs.effectiveVolume(actor,channel:sample.voiceChannel,
                                 independent:index?.story.theme?.mix?.independentChannels == true) > 0 {
            audio.prepareReplay(cue,paths:paths)
        } else if panel != nil, cue?.permit == nil {
            // A direct recording replaces the previous speculative audition.
            audio.cancelPreload(purge:false)
        }
        let origin=page, owner=replayBoundary, reading=reportReplay ? line?.id:nil
        let recovery: AudioRack.RecordingRecovery = { [weak self, weak source=index] rejected in
            guard let self, let source, self.index === source, let cue,
                  self.spokenID == sample.id, self.page == origin, self.replayBoundary == owner,
                  !self.audioSuspended, !self.loading, !self.exitCommitted, !self.isDemo,
                  !cue.isNarration || self.prefs.narrationMode != .off,
                  (preferred ?? self.playbackLanguage(for:sample,actor:actor)) == requested,
                  self.prefs.effectiveVolume(actor,channel:sample.voiceChannel,
                      independent:source.story.theme?.mix?.independentChannels == true) > 0 else { return nil }
            // A direct player can fail after reporting that it started. Drop its
            // provisional timing and callback before the replacement takes over.
            self.playback=nil
            self.playbackNote=nil
            self.soundingID=nil
            self.replayFailureVisible=nil
            guard let retry=cue.retrying(rejected,line:sample,index:source) else { return nil }
            return (retry,self.prefs)
        }
        audio.speak(cue?.take ?? sample.voice, paths:isDemo ? nil : paths, speaker:actor,
                    preference:requested, cue:cue, settings:prefs, channel:sample.voiceChannel,
                    originalPitch:originalPitch, recovery:recovery) { [weak self] result in
            guard let self, self.spokenID == sample.id else { return }
            if result == nil, let hint, let index=self.index, index.voiceSources?.visible === hint,
               let take=cue?.take ?? index.narration.binding(for:sample,language:requested)?.take {
                // A route interruption alone says nothing about the file.
                // Discard only the old hint; a visible row may recheck it.
                hint.settle(take,language:requested,paths:paths,present:nil)
            }
            if forHistory {
                if let result, result.isAI {
                    self.noteLocalReplay(sample.id,actor:actor,language:result.language)
                } else {
                    // A decoder can switch to a recorded fallback on the
                    // same ticket after starting an unusable cache entry.
                    self.localReplaySources[sample.id]=nil
                }
            }
            self.playback = result
            // A sealed stream reports its duration even if the route is not
            // ready. Its activity callback alone owns the playing indicator.
            if self.audio.streamingLanguage == nil || result == nil {
                self.soundingID = result != nil && self.audio.speaking ? sample.id : nil
            }
            guard cue != nil || ((self.previewing || reportReplay) && result == nil) else { return }
            self.describePlayback(sample, requested:requested, originalPitch:originalPitch)
            if reportReplay {
                let cycle=self.audio.voiceCycle, selected=sample.id
                let visible: @MainActor (Shelf) -> Bool = { host in
                    host.audio.voiceCycle == cycle && host.replayBoundary == owner && host.page == origin &&
                    host.line?.id == reading && host.spokenID == selected && host.panel == nil &&
                    !host.audioSuspended && !host.loading && !host.exitCommitted
                }
                if result != nil { self.replayFailureVisible = visible }
                if let note = self.playbackNote, visible(self) {
                    if result == nil { self.showPlaybackNotice(note) }
                    else if reading != selected, requested == .zh, result?.language == .ja,
                            sample.localSpeech == nil {
                        self.showNote("重播最近配音 · 中文缺失 · 日语")
                    } else { self.showNote(note) }
                }
            }
        }
    }

    private func describePlayback(_ sample: Dialogue, requested: VoiceLanguage, originalPitch: Bool) {
        let actor = index?.speechIdentity(for:sample) ?? sample.audioIdentity
        if let playback {
            if playback.language != requested {
                playbackNote = requested == .ja && playback.language == .zh
                    ? prefs.subtitles.ui("本句暂无可用日语配音，已播放同句中文。","この台詞は日本語で再生できないため、中国語版を再生しました。")
                    : "本句暂无中文配音，已回退日语原声"
                if sample.localSpeech != nil && requested == .zh {
                    switch audio.localState {
                    case .absent: playbackNote = "未找到端侧语音模型，已播放日语原声"
                    case .invalid: playbackNote = "端侧模型校验或载入失败，已播放日语原声"
                    case .unsupported: playbackNote = "端侧合成需要 iOS 18 或更新系统，已播放日语原声"
                    case .storage: playbackNote = "空间不足，已播放日语原声"
                    case .pressure: playbackNote = "可用内存不足，已播放日语原声"
                    case .loadFailure: playbackNote = "端侧语音暂时不可用，已播放日语原声"
                    case .checking: playbackNote = "正在准备端侧模型，已播放日语原声"
                    case .constrained: playbackNote = "设备发热或处于低电量模式，已播放日语原声"
                    default: break
                    }
                }
            } else if playback.pitchFallback && !playback.usedPitchUnit && !originalPitch {
                playbackNote = "当前音频输出暂不支持调音，已使用原调"
            } else if previewing {
                let shift = String(format: "%+.1f", playback.semitones)
                let label = playback.language == .ja && sample.voice?.clean == nil
                    ? (actor == NarrationCatalog.actor ? "日语旁白" : "日语配音")
                    : playback.language.label
                playbackNote = "\(label)  ·  \(shift) 半音"
            }
        } else if let failure=audio.voiceFailure {
            playbackNote = failure
        } else if audio.voiceActivationFailed {
            playbackNote = "音频输出暂不可用，请稍后重试"
        } else if prefs.effectiveVolume(actor,channel:sample.voiceChannel,
                                        independent:index?.story.theme?.mix?.independentChannels == true) == 0 {
            playbackNote = "配音音量为零"
        } else {
            playbackNote = "本句没有可播放的语音文件"
        }
    }

    var transcriptLine: Dialogue? {
        guard authoredInsert == nil, entrance == nil, engine?.awaitingChoice != true else { return nil }
        return engine?.transcriptLine
    }
    var replayCue: Dialogue? {
        guard authoredInsert == nil, entrance == nil else { return nil }
        return engine?.replayCue(where:{ canReplay($0) })
    }

    func replay() {
        replaySearch?.cancel()
        guard !loading, foreground, !workspacePaused else { return }
        if startFirstTakeIfNeeded() { return }
        if interrupted { requestAudioRecovery(replacing: .voice) { $0.replay() }; return }
        guard authoredInsert == nil, entrance == nil, let engine, let current = engine.current else {
            showNote("本段还没有可重播的配音")
            return
        }
        if isDemo {
            if let cue = replayCue { finishReplay(cue) }
            else { showNote("本段还没有可重播的配音") }
            return
        }
        guard let paths, let index else { reportMissingReplay(); return }
        if canReplayNow(current) { replay(current); return }
        guard !engine.trail.isEmpty else { showNote("本段还没有可重播的配音"); return }

        // Only a failed first choice needs a history walk. Never probe the
        // entire chapter synchronously on the caller's input turn.
        let settings = prefs, owner = replayBoundary, origin = page, cycle = audio.voiceCycle
        let state = audio.localState, mode = pace
        let generate = !constrained && (state == .ready || state == .detected || state == .checking)
        let cached = audio.replayCacheCheck()
        let lookup = Task.detached(priority:.userInitiated) {
            // The silent wait preceding a caption has the same ID as its
            // spoken form. A previous full visit to that ID remains eligible.
            var seen: Set<String> = engine.atWait ? [] : [current.id]
            var first = true
            return engine.replayCue { line in
                if first { first = false; return false }
                guard !Task.isCancelled, seen.insert(line.id).inserted else { return false }
                let actor = index.speechIdentity(for:line)
                let language = index.playbackLanguage(for:line,actor:actor,prefs:settings,paths:paths) { permit in
                    if generate { return true }
                    guard let candidate=SpeechCue(line:line,project:index.story.projectID,language:.ja,
                                                  narration:index.narration,roles:index.roles,paths:paths),
                          candidate.permit == permit else { return false }
                    return cached(candidate,paths)
                }
                if line.voice?.clean != nil {
                    return index.canReplayOriginal(line,language:language,paths:paths,
                                                   generate:generate,cached:cached)
                }
                guard line.voice == nil, settings.narrationMode != .off || NarrationKind.classify(line) != .prose,
                      let cue = SpeechCue(line:line, project:index.story.projectID, language:language,
                                          narration:index.narration, roles:index.roles, paths:paths,
                                          allowSameLineChinese:true,
                                          selectedLanguage:settings.speechLanguage(for:actor)),
                      !cue.isNarration || settings.narrationMode != .off else { return false }
                if paths.voiceClip(cue.take,language:language) != nil { return true }
                if let chinese=cue.sameLineChinese, paths.voiceClip(chinese,language:.zh) != nil { return true }
                guard cue.requiresSynthesis, cue.permit != nil else { return false }
                if let reference = cue.roleReference, !paths.hasRoleReference(reference) { return false }
                return generate || cached(cue,paths)
            }
        }
        replaySearch = lookup
        Task { @MainActor [weak self] in
            let found = await lookup.value
            guard let self, self.replaySearch == lookup else { return }
            self.replaySearch = nil
            guard !lookup.isCancelled, self.replayBoundary == owner, self.page == origin,
                  self.audio.voiceCycle == cycle, self.pace == mode, self.foreground,
                  !self.workspacePaused, !self.loading, !self.interrupted, self.panel == nil,
                  self.authoredInsert == nil, self.entrance == nil, self.line?.id == current.id,
                  self.prefs.voice == settings.voice, self.prefs.perSpeaker == settings.perSpeaker,
                  self.prefs.narratorEnabled == settings.narratorEnabled else { return }
            if let found { self.finishReplay(found) }
            else { self.showNote("本段还没有可重播的配音") }
        }
    }

    private func finishReplay(_ cue: Dialogue) {
        if line?.id != cue.id {
            let name = cue.speaker(in:prefs.subtitles).clean ?? "旁白"
            showNote("重播最近配音 · " + name)
        }
        replay(cue)
    }

    /// The transcript can be open while navigation is locked. Play the exact
    /// selected cue without committing a rewind or changing the current page.
    func replay(_ sample: Dialogue) {
        guard !loading else { return }
        if interrupted { requestAudioRecovery(replacing: .voice) { $0.replay(sample) }; return }
        guard foreground, !interrupted, !workspacePaused else { return }
        // A late tap must not cancel a paused take that still owns the resume point.
        if (authoredInsert != nil || entrance != nil) && sample.id == line?.id {
            let wasRead = panel == .history && engine?.trail.contains {
                $0.lineID == sample.id && $0.atWait != true && $0.choiceLabels == nil
            } == true
            guard wasRead else { return }
        }
        replaySearch?.cancel()
        guard canReplayNow(sample) else { reportMissingReplay(); return }
        let wasSkipping = pace == .skip
        let needsScore = skippedScore == nil
        if wasSkipping {
            leaveSkip()
            if !isDemo && needsScore { restoreScore() }
            prepareSpeech()
        }
        if panel == nil, sample.id == line?.id, startFirstTakeIfNeeded() { return }
        play(sample, reportReplay:panel == nil)
        if pace == .automatic { schedule() }
    }

    private func setAutomaticPreference(_ on: Bool) {
        awaitingFirstTake = nil
        if on { activatedWorks.insert(automaticKey) }
        else { activatedWorks.remove(automaticKey) }
        guard on != prefersAutomatic else { return }
        prefersAutomatic = on
        if !isDemo { UserDefaults.standard.set(on, forKey:automaticKey) }
    }

    /// A menu, a photo export and a system interruption can overlap. A single
    /// page-bound hold is consumed only after the last obstruction goes away.
    private func holdPace() {
        if pace == .automatic {
            let now = ProcessInfo.processInfo.systemUptime
            let elapsed = delayOrigin.flatMap { origin -> TimeInterval? in
                guard origin.token == page, origin.part == subpage else { return nil }
                return max(0, now - origin.start) * origin.rate
            }
            readingHold = ReadingHold(page:page, part:subpage, elapsed:elapsed)
            resetPaceTimer()
        } else if pace == .skip {
            if automaticAfterSkip && automaticArmed {
                readingHold = ReadingHold(page:page,part:subpage,elapsed:nil,caption:skippedCaption)
                resetPaceTimer()
            } else { stopPace() }
        }
    }

    private func resumeHeldPace() {
        // Another transient stop may have retired the timer during
        // suspension. Reconcile against the per-work intent, but never
        // unlock the first line, answer a choice, or replace a parked cue.
        if readingHold == nil, automaticArmed, pace == .manual, canRead,
           !loading, !audioSuspended, !exitCommitted, !exporting, !transferring,
           alert == nil, progress == nil, !resumePrompt, silentArrival != page {
            pace = .automatic
            schedule()
            return
        }
        guard let hold = readingHold else { return }
        guard hold.page == page, automaticArmed, !exitCommitted else {
            readingHold = nil
            return
        }
        guard canRead, !audioSuspended, !exporting, !transferring, pace == .manual else { return }
        pace = .automatic
        readingHold = nil
        presentSkippedCaption(hold.caption)
        if hold.part == subpage, let elapsed = hold.elapsed, !audio.speaking {
            let rate = prefs.playbackRate
            delayOrigin = (page,subpage,audio.voiceCycle,
                           ProcessInfo.processInfo.systemUptime - elapsed / rate,rate)
        }
        schedule()
    }

    private func resumeReading() {
        guard !audioSuspended, !exitCommitted, panel == nil else { return }
        resumeHeldPace()
        if entrance != nil { resumeEntrance() }
        else if authoredInsert != nil { resumeInsert() }
    }

    var automaticOnReturn: Bool {
        pace == .automatic || (readingHold?.page == page && automaticArmed)
    }

    func toggleAutomaticFromMenu() {
        guard panel == .menu, foreground, !workspacePaused, !loading, !exitCommitted,
              engine != nil, !stopped, !hidden else { return }
        let enable = !automaticSelected
        setAutomaticPreference(enable)
        // Change intent before closing. Otherwise one synchronous transition
        // could start the previous timer or advance an authored insert.
        readingHold = enable ? ReadingHold(page:page,part:subpage,elapsed:nil) : nil
        closePanelForAction()
        if interrupted { requestAudioRecovery() }
    }

    func toggleAutomatic() {
        guard !loading, !exitCommitted, !exporting else { return }
        guard canRead, foreground, !workspacePaused else { return }
        if automaticSelected { pauseReading(); return }
        if interrupted {
            // An explicit start during interruption remains armed until
            // the output becomes available.
            setAutomaticPreference(true)
            if readingHold?.page != page {
                readingHold = ReadingHold(page:page,part:subpage,elapsed:nil)
            }
            requestAudioRecovery()
            return
        }
        setAutomaticPreference(true)
        detachedVoice = nil
        if pace == .skip {
            automaticAfterSkip = true
            endSkip()
            return
        }
        stopPace()
        pace = .automatic
        if authoredInsert != nil { resumeInsert(); return }
        if entrance != nil { return }
        schedule()
    }

    private var canSkipUnread: Bool {
        prefs.skipUnread || (skipSource.held && readerFeatures.forceSkipUnread == true)
    }

    private func resumeMode(_ proposed: Pace?) -> Pace? {
        guard let proposed else { return nil }
        switch proposed {
        case .automatic:
            let supported = readerFeatures.initial(.resumeAutomatic) != nil
            return !supported || prefs.option(.resumeAutomatic,for:readerFeatures) ? .automatic : nil
        case .skip where skipSource == .button:
            return prefs.option(.resumeSkip,for:readerFeatures) ? .skip : nil
        default: return nil
        }
    }

    func beginSkip(source: SkipSource = .button) {
        guard canRead, !audioSuspended, !loading, !exitCommitted, !exporting, !transferring,
              pace != .skip else { return }
        let restore = automaticOnReturn
        stopPace()
        automaticAfterSkip = restore
        skipSource = source
        if engine?.index.story.performance != nil { audio.stopSceneEffect() }
        if authoredInsert == nil { cancelInsert() }
        pace = .skip
        if entrance != nil { finishEntrance() }
        audio.cancelPreload()
        if authoredInsert != nil { resumeInsert(); return }
        schedule()
    }

    private func flushSkippedScore() {
        guard let pending = skippedScore, foreground, !interrupted else { return }
        skippedScore = nil
        guard !isDemo, engine != nil, let paths else { return }
        audio.playScore(pending.key, paths:paths, volume:prefs.musicVolume)
    }

    func stopPace() {
        readingHold = nil
        resetPaceTimer()
    }

    private func resetPaceTimer(to next:Pace = .manual) {
        flushSkippedScore()
        automaticAfterSkip = false
        skippedCaption = nil
        pendingPace = nil
        skipSource = .button
        keySkip.reset()
        autoTask?.cancel()
        autoTask = nil
        delayOrigin = nil
        if pace != next {
            automaticRevision &+= 1
            pace = next
            if readingHold == nil, authoredInsert != nil { resumeInsert() }
        }
    }

    /// Only a user pause changes the durable preference. Stops imposed by a
    /// choice, end of story, unavailable output or a failed load do not.
    func pauseReading() {
        replaySearch?.cancel()
        setAutomaticPreference(false)
        if pace == .skip { endSkip() }
        else { stopPace() }
    }

    /// An automatic skip boundary is already about to present the next
    /// frame. Never play or schedule the previous caption on that path.
    private func leaveSkip() {
        guard pace == .skip else { return }
        resetPaceTimer(to:automaticAfterSkip && automaticArmed ? .automatic : .manual)
    }

    private func presentSkippedCaption(_ caption:SkippedCaption?) {
        guard let caption, caption.page == page, !isDemo, canRead, !audioSuspended,
              authoredInsert == nil, entrance == nil, engine?.atWait != true,
              let line, let paths else { return }
        if caption.needsScore { audio.playScore(line.bgm, paths:paths, volume:prefs.musicVolume) }
        if !audio.speaking && canReplay(line) { play(line) }
    }

    func endSkip() {
        guard pace == .skip else { return }
        guard canRead, !audioSuspended, !exitCommitted, !exporting, !transferring else {
            holdPace()
            return
        }
        let caption = skippedCaption
        leaveSkip()
        presentSkippedCaption(caption)
        prepareSpeech()
        if pace == .automatic { schedule() }
    }

    private func schedule() {
        autoTask?.cancel()
        guard canRead, !audioSuspended, !exitCommitted, !exporting,
              entrance == nil, insertStep == nil, authoredInsert == nil, let line, pace != .manual else { return }
        let instant = pace == .skip
        guard instant || !waitingForCaption else { return }
        let ticket = page
        let part = subpage
        let third = readerFeatures.messageStyle != nil
        let rate = prefs.playbackRate
        if instant || audio.speaking || delayOrigin?.token != ticket ||
            delayOrigin?.part != part || delayOrigin?.cycle != audio.voiceCycle {
            delayOrigin = nil
        }
        let estimate: Double
        if instant { estimate = 0.075 }
        else if delayOrigin != nil || revealNow || prefs.reducedMotion { estimate = 0 }
        else if revealPart == part {
            estimate = max(0,revealUntil - ProcessInfo.processInfo.systemUptime)
        } else if pageTimings.indices.contains(part) {
            estimate = pageTimings[part].duration
        } else if third {
            // The view will refine this once it measures phone or tablet rows.
            let languages = [line.primary(in:prefs.subtitles),line.secondary(in:prefs.subtitles)]
            let rows = languages.compactMap { $0 }.flatMap(CaptionTiming.unwrappedRows)
            estimate = CaptionTiming(rows:rows,preferences:prefs,features:readerFeatures).duration
        } else {
            let length = pageLengths.indices.contains(part) ? pageLengths[part] : line.primary(in:prefs.subtitles).count
            estimate = Double(max(0,length)) * prefs.typeDelay / (1_000 * prefs.playbackRate)
        }
        let wait = prefs.autoWait(for:readerFeatures) / (1_000 * rate)
        // An instantaneous page with no wait still has a presentation tick.
        let delay = third && estimate == 0 && wait == 0
            ? 1 / (CaptionTiming.ticksPerSecond * prefs.playbackRate) : estimate
        // Matching the current ticket is sufficient here. Checking the
        // filesystem again on every glyph/layout update can race an import.
        let cueID = line.id
        automaticWindow = (ticket,part,ProcessInfo.processInfo.systemUptime,delay,false)
        autoTask = Task { @MainActor [weak self] in
            do {
                if delay > 0 { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
                guard !Task.isCancelled, let self, self.page == ticket, self.subpage == part,
                      self.canRead, !self.audioSuspended, !self.exitCommitted, !self.exporting else { return }
                if !instant {
                    var remaining = wait
                    // Hidden captions bypass pagination in advance(). Wait here
                    // even when the last visible layout had unread subpages.
                    let preparing = self.spokenID == cueID && self.playback == nil
                    if (self.dialogueHidden || part + 1 >= self.pageCount || preparing) && self.audio.speaking {
                        // Carried speech overlaps the wait. For the third title the
                        // current line starts its entire wait after its voice ends.
                        let ownCue = self.spokenID == cueID
                        let since = ProcessInfo.processInfo.systemUptime
                        await self.audio.awaitSpeech()
                        try Task.checkCancellation()
                        if ownCue {
                            // Failed or interrupted output clears its take. Give
                            // the user the normal silent-line reading interval.
                            if !third, self.spokenID == cueID, self.playback != nil {
                                remaining = 0
                            }
                        } else {
                            remaining = max(0, wait - (ProcessInfo.processInfo.systemUptime - since))
                        }
                    }
                    if remaining > 0 {
                        let now = ProcessInfo.processInfo.systemUptime
                        let used = self.delayOrigin.map { max(0,now - $0.start) * $0.rate / rate } ?? 0
                        let start = now - used
                        // Carried speech may have already satisfied part of this wait.
                        self.delayOrigin = (ticket,part,self.audio.voiceCycle,start - (wait - remaining),rate)
                        self.automaticWindow = (ticket,part,start,remaining,true)
                        if remaining > used {
                            try await Task.sleep(nanoseconds:UInt64((remaining - used) * 1_000_000_000))
                        }
                    }
                }
                guard !Task.isCancelled, self.page == ticket, self.subpage == part,
                      self.entrance == nil, self.insertStep == nil, self.authoredInsert == nil, self.canRead,
                      !self.audioSuspended, !self.exitCommitted, !self.exporting else { return }
                // A replacement take can start while the old continuation or
                // the post-speech timer is pending. Join the new take before
                // leaving the line, even on a single-page or hidden caption.
                if !instant, self.audio.speaking, self.dialogueHidden || part + 1 >= self.pageCount {
                    self.schedule()
                    return
                }
                self.advance(byTimer: true)
            } catch { }
        }
    }

    private func saveAutomatic(force: Bool) {
        _ = submitCheckpoint(force:force, current:false)
    }

    private func submitCheckpoint(force: Bool, current: Bool) -> Bool {
        if engine?.finished == true && engine?.cursor.recall != nil { return true }
        guard engine != nil else { return true }
        guard let journal, var snapshot = takeSnapshot() else { return isDemo }
        // A gallery visit owns exactly one numbered autosave. It must not
        // replace the primary checkpoint, even if the application is killed.
        var destination=0
        if engine?.originalRecall == true {
            do {
                if recallSlot==nil {
                    #if os(iOS)
                    let reserved=cloudDelivery?.key
                    #else
                    let reserved:Int?=nil
                    #endif
                    recallSlot=try SaveBank(profile:journal.profile).newSlot(in:slots,excluding:reserved,pending:slotWrites)
                }
                guard let slot=recallSlot else { return false }
                destination=slot
                // Reconfirm the full checkpoint even on an unchanged replay:
                // a previous write may have failed. Reuse its timestamp only
                // when the same stop and subpage still own this exact slot.
                if let prior=slots[slot], let id=prior.checkpoint, id==snapshot.checkpoint,
                   prior.textPage==snapshot.textPage,prior.insertPosition==snapshot.insertPosition,
                   prior.cursor==snapshot.cursor {
                    snapshot.timestamp=prior.timestamp
                }
            } catch { report(error); return false }
        } else if !current, let previous = slots[0], previous.checkpoint == snapshot.checkpoint {
            snapshot = previous
        }
        snapshot.automatic = true
        setSlot(destination, destination == 0 || isDemo ? snapshot : snapshot.shortRecord)
        guard !isDemo else { return true }
        let selections: Set<String>? = selectionsDirty ? choiceHistory : nil
        selectionsDirty=false
        journal.submit(snapshot, destination:destination, choices:selections, force:force) { [weak self, visit=journalVisit] in
            guard let self, self.journal === journal else { return }
            self.showJournalNotice("自动存档失败，请检查可用空间",visit:visit)
        }
        return true
    }

    // A retry can be retired before AudioRack has a request to cancel.
    // Preserve only the status of the current settings visit.
    private func retireWaitingTrial() {
        guard foreground, !workspacePaused, trialRecovery != nil,
              trialRecovery == recoveryRequest, case .idle = voiceTrial,
              interruptionAction?.current(self) == true else { return }
        reportTrial(.cancelled)
    }

    func activityChanged(_ active: Bool) {
        guard !exitCommitted else { return }
        #if os(iOS)
        if foreground != active { watchVoiceStatus(active) }
        if !active { cloudDelivery?.cancel() }
        defer { cloudSaves?.foreground(active) }
        #endif
        if !active {
            if interrupted { interruptionWhileInactive = true }
            clearChoiceFocus()
            retireWaitingTrial()
            recoveryRequest = nil
        }
        if active {
            refreshRenderer()
            if !foreground {
                if let paths { audio.configureVoice(paths: paths) }
                readSettings(explicit: false)
            }
        }
        foreground = active
        if active, let deliver=pendingPhotoFeedback {
            pendingPhotoFeedback=nil
            deliver()
        }
        if active && interrupted {
            requestAudioRecovery()
            return
        }
        if active && !interrupted {
            guard !workspacePaused else { return }
            // Install the new track while the driver is still paused. It must
            // not briefly resume the old song when returning to the app.
            flushSkippedScore()
            audio.resume()
            resumeReading()
            prepareSpeech()
        } else {
            holdPace()
            suspendEntrance()
            if authoredInsert != nil { suspendInsert() } else { cancelInsert() }
            sampleAuditionActive = false
            audio.pause()
            releaseSpareAudio()
            flushSettings()
            if !transferring {
                saveAutomatic(force: true)
                if isDemo || journal == nil { writer.sync {} }
                else { _ = synchronizeReadHistory() }
            }
        }
    }

    func audioInterrupted(_ event: Notification) {
        defer { prepareSpeech() }
        guard let value = event.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: value) else { return }
        let action = interruptionAction
        let recoveringTrial=trialRecovery != nil
        if type == .began { retireWaitingTrial() }
        recoveryRequest = nil
        if type == .began {
            let reason = event.userInfo?[AVAudioSessionInterruptionReasonKey] as? UInt
            let suspended = reason == AVAudioSession.InterruptionReason.appWasSuspended.rawValue
            interruptionWhileInactive = suspended || !foreground || (interrupted && interruptionWhileInactive)
            // iOS 16 and later report suspension through the scene lifecycle.
            // Keep the flag latched until recovery, even across repeated begins.
            interrupted = true
            sampleAuditionActive = false
            suspendEntrance()
            if authoredInsert != nil { suspendInsert() } else { cancelInsert() }
            audio.pause()
            holdPace()
            // An interruption reporting a prior suspension can be delivered
            // *after* foregrounding and need not have an end notification.
            if interruptionWhileInactive && foreground { requestAudioRecovery() }
        } else {
            guard interrupted else { return }
            let options = event.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            let shouldResume = AVAudioSession.InterruptionOptions(rawValue:options ?? 0).contains(.shouldResume)
            // Suspension can end with absent *or empty* options. Keep the
            // paused sample cursor. Probe the session after activation before
            // letting the reader clock run. Route removal is handled separately.
            if !shouldResume && interruptionWhileInactive {
                if foreground && !workspacePaused { requestAudioRecovery() }
                return
            }
            interruptionWhileInactive = false
            if !shouldResume { filmPauseRevision &+= 1 }
            interrupted = false
            if !shouldResume {
                if recoveringTrial, foreground, !workspacePaused, action?.current(self) == true {
                    reportTrial(.cancelled)
                }
                let stopped = foreground && (audio.speaking || audio.suspendedSpeaking || musicIndex != nil ||
                    (!workspacePaused && action?.current(self) == true))
                discardPlayback()
                if stopped { showPlaybackNotice("音频中断后已停止，请点按重播",bus:.output) }
            }
            if foreground && !workspacePaused {
                flushSkippedScore()
                // A user tap may be queued when the normal interruption end
                // beats the fallback probe. Suppress only the old stream being
                // replaced, before allowing the remaining players to resume.
                let pending = shouldResume && action?.current(self) == true ? action : nil
                resumeTransport(replacing:pending?.replaces)
                if let pending, pending.current(self) { pending.run(self) }
            }
        }
    }

    private func resumeTransport(replacing stream: ParkedStream?) {
        switch stream {
        case .voice: audio.stopVoice()
        case .music: audio.stopScore()
        case .audition: audio.stopVoice(); audio.stopScore()
        case nil: break
        }
        audio.resume()
        resumeReading()
    }

    /// Silence the current transport without losing the selected song,
    /// previous completed preview, caption, or the reader's place.
    private func discardPlayback(rebuild: Bool = false) {
        if entrance != nil || authoredInsert != nil {
            silentArrival = page
            stageSound = nil
        }
        let cancelledPreview = previewing && audio.speaking
        abandonReading()
        if rebuild { audio.resetOutput() } else { audio.stopAll() }
        if cancelledPreview {
            previewing = false
            spokenID = nil
            playback = nil
            playbackNote = nil
        }
        sampleAuditionActive = false
        musicIndex = nil
        musicPaused = false
        musicReady = false
        skippedScore = nil
        needsStageScore = true
    }

    /// iOS can deliver an interruption without an end notification. A normal
    /// end may still be queued just after foregrounding. Let it win first.
    /// A foreground recovery continues parked samples in place. It must
    /// neither reissue a cue nor override a later interruption / route loss.
    private func requestAudioRecovery(replacing stream: ParkedStream? = nil,
                                      attempt: Int = 0,
                                      _ retry: (@MainActor (Shelf) -> Void)? = nil) {
        guard interrupted, foreground, !workspacePaused, !exitCommitted, retry == nil || !loading else { return }
        // Duplicate foreground notifications cannot supersede a real tap.
        if retry == nil, interruptionAction?.current(self) == true { return }
        let request = UUID(), savedPage = page, savedPanel = panel
        let savedFocus = audioFocusRevision
        recoveryRequest = request
        if let retry {
            interruptionAction = ({ host in
                !host.loading && host.page == savedPage && host.panel == savedPanel &&
                    host.audioFocusRevision == savedFocus
            }, stream, retry)
        }
        // A recovery belongs to the exact tuning page that requested it.
        // A background session probe has no cancellable preview.
        if retry != nil, editorPanel != nil { editorRecovery = audioFocusRevision }
        let delay: DispatchTimeInterval = retry == nil ? .milliseconds(350 << attempt) : .milliseconds(60)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.recoveryRequest == request, self.interrupted,
                  self.foreground, !self.workspacePaused, !self.exitCommitted else { return }
            self.audio.checkSession { [weak self] ready in
                guard let self, self.recoveryRequest == request, self.interrupted,
                      self.foreground, !self.workspacePaused, !self.exitCommitted else { return }
                let recoveringTrial=self.trialRecovery == request
                self.recoveryRequest = nil
                let sameFocus = self.page == savedPage && self.panel == savedPanel && self.audioFocusRevision == savedFocus
                guard ready else {
                    // The scene can be active before iOS has returned our
                    // audio route. Retry only this passive foreground probe,
                    // never an explicit play or any operation with side effects.
                    if retry == nil, self.interruptionWhileInactive, attempt < 2, !self.exitCommitted {
                        self.requestAudioRecovery(attempt:attempt + 1)
                    }
                    if sameFocus && recoveringTrial && retry != nil { self.reportTrial(.failed(.playback)) }
                    if sameFocus && retry != nil { self.showPlaybackNotice("音频输出暂不可用，请稍后重试",bus:.output) }
                    return
                }
                self.interruptionWhileInactive = false
                self.interrupted = false
                self.flushSkippedScore()
                self.resumeTransport(replacing:sameFocus ? stream : nil)
                self.prepareSpeech()
                if sameFocus { retry?(self) }
            }
        }
    }

    func audioRouteChanged(_ event: Notification) {
        guard let raw = event.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: raw) else { return }
        switch reason {
        case .oldDeviceUnavailable, .noSuitableRouteForCategory:
            // Never send a private take from removed headphones to the speaker.
            audioOutputLost(reason)
        case .newDeviceAvailable, .routeConfigurationChange, .override, .wakeFromSleep:
            audio.routeChanged()
        default: break
        }
    }

    func audioOutputLost(_ reason: AVAudioSession.RouteChangeReason? = nil) {
        filmPauseRevision &+= 1
        index?.voiceSources?.visible.reset()
        // A media-services reset may arrive without a preceding route event.
        // Keep the route-specific reason and post at most one notice.
        // A settings trial owns its own ticket, separate from the story voice.
        let trialPlaying: Bool
        switch voiceTrial {
        case .streaming, .playing: trialPlaying = true
        default: trialPlaying = false
        }
        let playing = audio.speaking || audio.suspendedSpeaking || musicIndex != nil || sampleAuditionActive || trialPlaying
        if foreground, !workspacePaused, playing || interruptionAction?.current(self) == true {
            let message: String
            switch playing ? reason : nil {
            case .oldDeviceUnavailable: message = "音频设备已断开，已停止播放"
            case .noSuitableRouteForCategory: message = "暂无可用音频输出，已停止播放"
            default: message = "音频输出暂不可用，请稍后重试"
            }
            showPlaybackNotice(message,bus:.output)
        }
        // Retire even a pending button release from the previous route.
        // Its generation change cancels any outstanding replay lookup too.
        choiceGeneration &+= 1
        retireWaitingTrial()
        recoveryRequest = nil
        stopPace()
        discardPlayback(rebuild:true)
    }

    func audioEngineChanged(_ event: Notification) {
        if let engine = event.object as? AVAudioEngine { audio.engineChanged(engine) }
    }

    /// A successful restart can arrive before the previous warning times out.
    /// Only dismiss that exact warning. Another note may now own the banner.
    private enum NoticeBus { case output, voice, music, effect }
    private var playbackNotice: (timer:Task<Void, Never>, bus:NoticeBus)?
    private func showPlaybackNotice(_ message: String, bus:NoticeBus = .voice) {
        showNote(message)
        if let noteTask { playbackNotice = (noteTask,bus) }
    }

    private func confirmPlayback(_ bus:NoticeBus = .voice) {
        guard let pending = playbackNotice,
              pending.bus == .output || pending.bus == bus else { return }
        playbackNotice = nil
        guard noteTask == pending.timer else { return }
        pending.timer.cancel()
        noteTask = nil
        note = nil
    }

    func showNote(_ message: String) {
        noteTask?.cancel()
        note = message
        noteTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 2_200_000_000) } catch { return }
            guard !Task.isCancelled else { return }
            self?.note = nil
        }
    }

    // An add-only prompt may resolve before the scene becomes active.
    // Defer feedback only. Never resubmit the captured image on activation.
    func showPhotoNote(_ message:String, origin:PhotoOrigin, surface:PhotoSurface?, saved:Bool=false) {
        guard !exitCommitted, photoOrigin(surface)==origin else { return }
        guard foreground else {
            pendingPhotoFeedback={ [weak self,weak surface] in
                self?.showPhotoNote(message,origin:origin,surface:surface,saved:saved)
            }
            return
        }
        guard !workspacePaused, !loading, !selectFile, !resumePrompt, alert==nil, progress==nil else { return }
        showNote(message)
        displayedPhoto=(origin,surface,photoAttempt)
        // The display can be retired by a child without a route change.
        surface?.onRetire={ [weak self,weak surface] in
            guard let self, let surface, let shown=self.displayedPhoto,
                  shown.surface === surface, shown.attempt == self.photoAttempt else { return }
            self.objectWillChange.send()
        }
        if saved { haptic() }
    }

    func report(_ error: Error) {
        stopPace()
        panels.dismiss()
        returnPanelReading()
        alert = error.localizedDescription
    }

    func haptic() {
        if prefs.haptics { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    }
}

extension Shelf {
    struct AutomaticProgress: Sendable, Equatable {
        enum Phase: Sendable { case preparing, synthesizing, voice, reveal, delay, paused }
        let phase: Phase
        let fraction: Double?
        /// Voice times are measured on the actual source, without rate scaling.
        /// Remaining time accounts for the current rate. Timers use wall seconds.
        let elapsed: Double?
        let duration: Double?
        let remaining: Double?
        let language: VoiceLanguage?
        let muted: Bool
        let textPage: Int
        let pageCount: Int
    }

    func captionPosition(token: UUID, part: Int) async -> Double? {
        guard page == token, part == subpage, let cycle=voicePageCycle, playback != nil,
              let position=await audio.voicePosition(for:cycle),
              page == token, part == subpage, voicePageCycle == cycle else { return nil }
        return position.seconds
    }

    /// Pull from a small, visible indicator. Nothing here publishes periodic
    /// changes on Shelf or requests a render of the full game.
    func automaticProgress() async -> AutomaticProgress? {
        guard pace == .automatic, !Task.isCancelled else { return nil }
        let token=page, part=subpage, cycle=audio.voiceCycle, revision=automaticRevision
        // A carried take only blocks a hidden caption or its last text page.
        let currentTake = spokenID != nil && spokenID == line?.id
        let meterSpeech = audio.speaking && (currentTake || dialogueHidden || part + 1 >= pageCount)
        func snapshot(_ phase:AutomaticProgress.Phase, _ elapsed:Double?=nil,
                      _ duration:Double?=nil, rate:Double=1) -> AutomaticProgress {
            var fraction:Double?
            var remaining:Double?
            if let elapsed,let duration,duration>0,rate>0 {
                fraction=min(1,max(0,elapsed/duration))
                remaining=max(0,duration-elapsed)/rate
            }
            return AutomaticProgress(phase:phase,fraction:fraction,elapsed:elapsed,duration:duration,
                                     remaining:remaining,language:meterSpeech ? (playback?.language ?? audio.streamingLanguage) : nil,
                                      muted:audio.voiceMuted || systemOutputMuted,
                                      textPage:min(max(0,part),pageCount-1)+1,pageCount:pageCount)
        }
        guard canRead, !audioSuspended else { return snapshot(.paused) }
        if meterSpeech {
            // A live model has not determined the end of this take yet. Show
            // actual elapsed media time, never a guessed length or fraction.
            if playback == nil, audio.streamingLanguage != nil {
                let elapsed=await audio.streamingPosition(for:cycle)
                guard !Task.isCancelled, pace == .automatic, token==page, part==subpage,
                      revision==automaticRevision, cycle==audio.voiceCycle, audio.speaking else { return nil }
                guard canRead, !audioSuspended else { return snapshot(.paused) }
                if let elapsed { return snapshot(.voice,elapsed) }
            }
            guard playback != nil else { return snapshot(audio.synthesizingNarration ? .synthesizing : .preparing) }
            let position=await audio.voicePosition(for:cycle,includeMuted:true)
            guard !Task.isCancelled, pace == .automatic, token==page, part==subpage,
                  revision==automaticRevision, cycle==audio.voiceCycle, audio.speaking else { return nil }
            guard canRead, !audioSuspended else { return snapshot(.paused) }
            // A prepared player may still be waiting for its first render
            // timestamp, including immediately after a route rebuild.
            guard let position else { return snapshot(.preparing) }
            return snapshot(.voice,position.seconds,position.duration,rate:position.rate)
        }
        guard let timer=automaticWindow, timer.token==token,timer.part==part else {
            return snapshot(.preparing)
        }
        let elapsed=max(0,ProcessInfo.processInfo.systemUptime-timer.start)
        return snapshot(timer.delay ? .delay : .reveal,min(elapsed,timer.duration),timer.duration)
    }
}
