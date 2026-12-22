import SwiftUI
import AVFoundation

enum Pace { case manual, automatic, skip }

@MainActor
final class Shelf: ObservableObject {
    @Published private(set) var index: StoryIndex?
    @Published private(set) var engine: ReaderCore?
    @Published private(set) var paths: MediaPaths?
    @Published private(set) var slots: [Int: Bookmark] = [:]
    @Published private(set) var visited: Set<String> = []
    @Published private(set) var prefs = Preferences() {
        didSet {
            audio.volumes(prefs)
            if pace == .automatic, oldValue.speed != prefs.speed || oldValue.autoWait != prefs.autoWait {
                schedule()
            }
            if let encoded = try? JSONEncoder().encode(prefs) {
                UserDefaults.standard.set(encoded, forKey: prefsKey)
                if prefs != oldValue { publishSettings() }
            }
        }
    }

    @Published private var panels = ReaderPanels()
    private var settingsOnEntry: Preferences?
    var canRevertSettings: Bool { settingsOnEntry.map { $0 != prefs } ?? false }
    var panel: ReaderPanel? { panels.current }
    var menuInPath: Bool { panels.containsMenu }
    @Published var hidden = false
    @Published private(set) var dialogueHidden = false
    @Published var selectFile = false
    @Published var alert: String?
    @Published private(set) var note: String?
    @Published private(set) var pace: Pace = .manual
    @Published private(set) var loading = true
    @Published private(set) var loadingMessage: String?
    @Published private(set) var progress: ImportProgress?
    @Published private(set) var playback: AudioRack.Playback?
    @Published private(set) var spokenID: String?
    @Published private(set) var soundingID: String?
    var textConcealed: Bool {
        dialogueHidden || (prefs.hideDuringSpeech && soundingID != nil && soundingID == line?.id)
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
            if soundingID != nil {
                return "正在播放 · " + (playbackNote ?? "配音")
            }
            if playback == nil { return playbackNote ?? "准备播放…" }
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
    @Published private(set) var page = UUID()
    @Published private(set) var previewing = false
    @Published private(set) var classic: ClassicSkin?
    @Published var classicWrite = false
    @Published var filePage = 0
    @Published private(set) var fileMemos:[Int:String] = [:]
    var pageMemo:String { fileMemos[filePage] ?? "" }
    @Published private(set) var musicIndex: Int?
    @Published private(set) var musicPaused = false
    static let quickSlot = SaveBank.quick
    @Published var resumePrompt = false
    @Published private(set) var insertStep: Int?
    private var insertTask: Task<Void,Never>?
    var activeFrame: FrameSpec {
        FrameSpec(line, flags:engine?.cursor.flags ?? [:], step:insertStep)
    }
    @Published var subpage = 0
    @Published var exporting = false
    @Published private(set) var seenVariants: Set<String> = []
    @Published private(set) var choiceHistory: Set<String> = []
    @Published private(set) var readingMemory = false
    @Published var recallGroup: String?
    private(set) var recallFocus: String?
    private struct RecallReturn {
        let panels: ReaderPanels
        let reader: ReaderCore?
        let live: Bookmark?
        let chapterJump: Bool
    }
    private var recallReturn: RecallReturn?
    private var selectionsDirty = false
    @Published private(set) var revealNow = false
    private var revealUntil = 0.0
    func setRevealDeadline(_ duration:Double, token:UUID, part:Int) {
        guard page == token, subpage == part else { return }
        revealUntil = ProcessInfo.processInfo.systemUptime + duration
    }
    func confirmBinding(_ key:ConfirmationKind) -> Binding<Bool> {
        Binding(get:{ self.prefs.confirm(key) },set:{ self.prefs.setConfirm(key,$0) })
    }
    func setAllConfirmations(_ value:Bool) {
        var options=prefs
        for item in ConfirmationKind.allCases { options.setConfirm(item,value) }
        prefs=options
    }
    func setChoice(_ name:String,_ offset:Int) { prefs.choose(name,offset) }
    func navigate(_ kind:ConfirmationKind) {
        do {
            try engine?.navigate(kind)
            if engine?.finished == true && engine?.cursor.recall != nil { finishRecall(); return }
            openPage()
        } catch { report(error) }
    }
    func endSession(_ kind:ConfirmationKind) {
        if kind == .memory && engine?.cursor.recall != nil { finishRecall(); return }
        returnHome()
        if kind == .exit { audio.stopAll() }
        if kind == .memory { show(.library) }
    }
    private(set) var pageCount = 1
    private var pageLengths: [Int] = []
    private var seekLastPage = false
    var canGoBack: Bool { subpage > 0 || engine?.trail.isEmpty == false }
    private var checkpoint = UUID()
    private var archivedLive = false
    private var hasSavedVariants = false
    var canvas: CanvasSpec { index?.story.stageSize ?? .standard }
    var latestPage: Int { max(0, ((slots.keys.max() ?? 1) - 1) / StageLayout.perPage) }
    var pageNumbers: [Int] {
        let occupied = slots.keys.filter { $0 > 0 }.map { ($0 - 1) / StageLayout.perPage }
        let next = min(StageLayout.maxPage, latestPage + 1)
        return Set(occupied + Array(fileMemos.keys) + [0, filePage, latestPage, next]).sorted()
    }

    func toggleTextLayout() { setTextLayout(margin: !prefs.marginText) }

    func setTextLayout(margin: Bool) {
        stopPace()
        dialogueHidden = false
        guard prefs.marginText != margin else { return }
        prefs.useMarginText = margin
        subpage = 0
        pageCount = 1
        pageLengths = []
        if engine != nil { updateCheckpoint() }
    }

    func toggleDialogue() {
        guard !stopped else { return }
        stopPace()
        dialogueHidden.toggle()
    }

    func trackTextPages(_ lengths: [Int], for token: UUID) {
        guard page == token else { return }
        let changed = pageLengths != lengths
        pageLengths = lengths
        pageCount = max(1,lengths.count)
        if seekLastPage {
            seekLastPage = false
            subpage = pageCount - 1
            if subpage > 0 { updateCheckpoint() }
        } else if subpage >= pageCount { subpage = pageCount - 1 }
        if changed && pace == .automatic { schedule() }
    }

    func browseText(_ delta: Int) {
        guard canRead else { return }
        stopPace()
        if (0..<pageCount).contains(subpage + delta) {
            subpage += delta
            revealNow = true
            updateCheckpoint()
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
        item.textPage = subpage
        if item.place?.clean == nil {
            item.place = engine?.trail.reversed().compactMap { index?.line($0.lineID)?.place?.clean }.first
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
    private var settingsFile: SettingsFile?
    private var readingFile = false
    private var expectSaveFile = false
    @Published private(set) var transferring = false
    @Published private(set) var fileReport: String?

    private func publishSettings() {
        guard !isDemo, !readingFile, let file = settingsFile else { return }
        file.submit(prefs) { [weak self, weak file] detail in
            Task { @MainActor [weak self, weak file] in
                guard let self, let file, self.settingsFile === file else { return }
                self.showNote(detail)
            }
        }
    }

    func readSettings(explicit: Bool = true) {
        guard let file = settingsFile, !loading, progress == nil else { return }
        let current = prefs
        Task {
            do {
                let updated = try await file.open(current)
                guard settingsFile === file, prefs == current else { return }
                if updated != current {
                    readingFile = true
                    prefs = updated
                    readingFile = false
                    if current.marginText != updated.marginText || current.textSize != updated.textSize ||
                       current.font != updated.font || current.subtitles != updated.subtitles {
                        subpage = 0
                        pageCount = 1
                        pageLengths = []
                    }
                    applyStorySettings()
                    showNote("已读取「文件」中的设置")
                } else if explicit { showNote("设置已是最新版本") }
            } catch {
                guard settingsFile === file else { return }
                if explicit { alert = error.localizedDescription }
                else { showNote("设置.json 未生效，请检查文件") }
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
        expectSaveFile = true
        selectFile = true
    }

    func receiveFile(_ url: URL) {
        if expectSaveFile { transferSaves(source: url) }
        else { importPack(url) }
        expectSaveFile = false
    }

    /// Only the management screen starts a transfer. It is outside live
    /// playback. Leave the active checkpoint and current page untouched.
    func transferSaves(source: URL? = nil) {
        guard progress == nil, !isDemo, let paths, let index else { return }
        stopPace()
        saveAutomatic(force: true)
        fileReport = nil
        transferring = true
        progress = ImportProgress(fraction: 0, message: source == nil ? "写入「文件」" : "检查作品和存档")
        Task {
            defer { progress = nil; transferring = false }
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
                                let saved = try transfer.export()
                                continuation.resume(returning: ("已导出至游戏数据／\(transfer.docs.project)／存档／\(saved.lastPathComponent)", nil))
                            }
                        } catch { continuation.resume(throwing: error) }
                    }
                }
                if let history = result.1 {
                    slots = history.slots
                    fileMemos = history.memos
                    visited.formUnion(history.visited)
                    seenVariants.formUnion(history.variants)
                    choiceHistory.formUnion(history.choices)
                    filePage = latestPage
                }
                fileReport = result.0
                showNote(source == nil ? "存档已导出" : result.0)
            } catch { alert = error.localizedDescription }
        }
    }

    private var profile: MediaPaths?
    private let audio = AudioRack()
    var speechWindow: VoiceWindow { audio.speechWindow }
    private let writer = DispatchQueue(label: "reader.checkpoint", qos: .utility)
    private var autoTask: Task<Void, Never>?
    private var noteTask: Task<Void, Never>?
    private var importTask: Task<(MediaPaths, StoryIndex), Error>?
    private var started = false
    private var interrupted = false
    @Published private(set) var foreground = true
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

    func refreshRenderer() {
        let next = RendererOptions()
        if next != renderer { renderer = next }
        updatePerformance()
    }
    private var dirty = 0


    var line: Dialogue? { engine?.current }
    var scene: SceneBook? { engine?.scene }
    var stopped: Bool { engine?.finished == true || engine?.awaitingChoice == true }
    var canRead: Bool { engine != nil && !stopped && panel == nil && !hidden }
    var currentVoice: VoiceLanguage { prefs.language(for: line?.audioIdentity ?? "") }

    func resetPreferences() {
        replacePreferences(with: Preferences.defaults(for:index?.story.theme?.mix))
    }

    func revertSettings() {
        guard panel == .settings || panel == .speakers, let settingsOnEntry else { return }
        replacePreferences(with: settingsOnEntry)
    }

    // One assignment keeps the Files document and mixer in sync, including nested
    // dictionaries. Returning to another tab does not change the entry snapshot.
    private func replacePreferences(with next: Preferences) {
        stopAudition()
        audio.stopPreviewEffects()
        guard next != prefs else { return }
        let reshape = next.marginText != prefs.marginText || next.subtitles != prefs.subtitles ||
            next.textSize != prefs.textSize || next.font != prefs.font || next.bold != prefs.bold
        if reshape {
            subpage = 0
            pageCount = 1
            pageLengths = []
        }
        prefs = next
        applyStorySettings()
    }

    func bind<Value>(_ key: WritableKeyPath<Preferences, Value>) -> Binding<Value> {
        Binding(get: { self.prefs[keyPath: key] }, set: { self.prefs[keyPath: key] = $0 })
    }

    func speakerBinding(_ speaker: String) -> Binding<VoiceLanguage?> {
        Binding(get: { self.prefs.perSpeaker[speaker] }, set: { self.prefs.perSpeaker[speaker] = $0 })
    }

    func gainBinding(_ name: String) -> Binding<Double> {
        Binding(get: { self.prefs.gain(for:name) }, set: { self.prefs.setGain($0,speaker:name) })
    }

    func pitchBinding(_ speaker: String, language: VoiceLanguage) -> Binding<Double> {
        Binding(get: { self.prefs.pitch(for: speaker, language: language) }, set: {
            self.prefs.setPitch($0, speaker: speaker, language: language)
        })
    }

    func flagBinding(_ setting: ScriptSetting) -> Binding<Bool> {
        Binding(get: { self.prefs.toggles[setting.flag] ?? setting.enabled },
                set: {
                    self.prefs.toggles[setting.flag] = $0
                    if self.index?.story.toggles?.contains(where:{ $0.flag == setting.flag }) == true {
                        self.applyStorySettings()
                    }
                })
    }

    private func recordFrameState() {
        guard let record = line?.frameRecord(flags:engine?.cursor.flags ?? [:]) else { return }
        if seenVariants.insert(record).inserted { hasSavedVariants = true }
    }

    private func applyStorySettings() {
        guard engine != nil else { return }
        engine?.applySettings(prefs.initialFlags(index?.story.toggles))
        if let flag = line?.insert?.flag, engine?.cursor.flags[flag] != 1 { cancelInsert() }
        recordFrameState()
        updateCheckpoint()
    }

    func filmPresentation(_ playing: Bool) {
        if playing { audio.stopAll() }
        else if panel == .chronicle { playPanelMusic(.chronicle) }
        else { restoreScore() }
    }

    func launch() async {
        guard !started else { return }
        started = true
        audio.didFinish = { [weak self] in self?.soundingID = nil }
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
        guard !isDemo, let profile, slots[0] != nil, !archivedLive else { return true }
        do {
            var copy = slots
            _ = try SaveBank(profile: profile).archiveLatest(&copy)
            slots = copy
            archivedLive = true
            return true
        } catch {
            alert = "上次进度尚未另存。请检查本机储存空间后重试。"
            return false
        }
    }

    func chooseResume(_ keep: Bool) {
        guard preserveSession() else { return }
        resumePrompt = false
        if keep { load(0) } else { start() }
    }

    func reload() async {
        guard progress == nil else { return }
        loading = true
        loadingMessage = nil
        cancelInsert()
        audio.stopAll()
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
            self.paths = paths
            #if targetEnvironment(simulator)
            let sampleMode = isDemo || ProcessInfo.processInfo.arguments.contains("-SessionCheck")
            #else
            let sampleMode = isDemo
            #endif
            let loaded = try await Task.detached(priority: .userInitiated) {
                if sampleMode { return try InterfaceDemo.sample() }
                return try paths.readStory()
            }.value
            await configure(loaded, paths: paths)
            if ProcessInfo.processInfo.arguments.contains("-UITestDemo") { start() }
            #if targetEnvironment(simulator)
            if isDemo && classic != nil && ProcessInfo.processInfo.arguments.contains("-ClassicSlots") {
                var sample = try ReaderCore(index: loaded)
                for (number, chapter) in loaded.story.scenes.enumerated() {
                    try sample.start(chapter: chapter.id)
                    slots[number + 1] = sample.snapshot()
                }
                showSlots(writing: false)
            }
            #endif
        } catch {
            loadingMessage = error.localizedDescription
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

    private func configure(_ loaded: StoryIndex, paths: MediaPaths) async {
        let saveArea = paths.saveArea(for: isDemo ? "demo" : loaded.story.projectID)
        async let saved = readHistory(saveArea)
        await Compositor.flushAll()
        let theme = loaded.story.theme
        let prepared = await Task.detached(priority: .userInitiated) { () -> ClassicSkin? in
            guard theme?.style == "original" || theme?.style == "classic" else { return nil }
            let skin = ClassicSkin(theme:theme, media:paths)
            skin.prepareForReading()
            return skin
        }.value
        let history = await saved
        self.paths = paths
        audio.configureVoice(paths: paths, changeProject: true)
        resumePrompt = false
        archivedLive = false
        seenVariants = []
        hasSavedVariants = false
        settingsFile = nil
        fileReport = nil
        index = loaded
        recallReturn = nil
        recallFocus = nil
        recallGroup = nil
        loadingMessage = nil
        engine = nil
        hidden = false
        dialogueHidden = false
        panels.dismiss()
        var options = Preferences.defaults(for:theme?.mix)
        if let data = UserDefaults.standard.data(forKey: prefsKey),
           let previous = try? JSONDecoder().decode(Preferences.self, from: data) {
            options = previous
        }
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-VoiceProof") { options.voice = .zh }
        #endif
        options.sanitize(hasJapanese: loaded.hasJapanese)
        if !isDemo {
            do {
                let docs = try ProfileDocuments(paths: paths, project: loaded.story.projectID)
                var flags: [Int: Bool] = [:]
                for setting in loaded.story.documentSwitches { flags[setting.flag] = setting.enabled }
                let file = SettingsFile(docs, flags: flags, japanese: loaded.hasJapanese)
                settingsFile = file
                options = try await file.open(options)
            } catch { showNote("设置.json 未载入，沿用上次有效设置") }
        }
        readingFile = true
        prefs = options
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
        profile = saveArea
        visited = history?.visited ?? []
        seenVariants = history?.variants ?? []
        choiceHistory = history?.choices ?? []
        selectionsDirty = false
        readingMemory = false
        slots = history?.slots ?? [:]
        filePage = history?.page ?? 0
        fileMemos = history?.memos ?? [:]
        dirty = 0
        titleSound()
    }

    private func titleSound() {
        guard !isDemo, let key = index?.story.theme?.titleBgm else { return }
        audio.playScore(key, paths:paths, volume: prefs.musicVolume)
    }

    func listen(_ number: Int) {
        guard let tracks = classic?.tracks, tracks.indices.contains(number), let paths else { return }
        musicIndex = number
        musicPaused = false
        audio.playScore(tracks[number], paths:paths, volume: prefs.musicVolume)
    }

    func audition(_ clip:ListeningClip) {
        guard panel == .music, let paths, clip.valid else { return }
        stopTrack()
        var options = prefs
        options.speed = 1
        if clip.kind == .effect { options.volume = prefs.effectVolume }
        guard options.volume > 0 else {
            showNote(clip.kind == .effect ? "音效音量为零" : "配音音量为零")
            return
        }
        previewing = true
        spokenID = "!" + clip.key
        audio.speak(clip.key,paths:paths,speaker:"",preference:.ja,settings:options,
                    originalPitch:true,library:true) { [weak self] result in
            guard let self, self.panel == .music, self.spokenID == "!" + clip.key else { return }
            self.soundingID = result != nil && self.audio.speaking ? self.spokenID : nil
            if result == nil { self.showNote("无法播放这段录音") }
        }
    }

    /// The tuning panel uses the game's fixed reference take at its original
    /// speed. It follows actor gain and pitch without consulting the dub cache.
    func previewReference(_ clip: ListeningClip) {
        guard panel == .settings || panel == .speakers, let paths,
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
                    settings:options, channel:channel, originalPitch:channel == 0, library:true) { [weak self] result in
            guard let self, self.previewing, self.spokenID == tag,
                  self.panel == .settings || self.panel == .speakers else { return }
            self.playback = result
            self.soundingID = result != nil && self.audio.speaking ? tag : nil
            if result != nil {
                self.playbackNote = bound.title + " · 日语样音"
            } else {
                let silent = self.prefs.effectiveVolume(role,channel:channel) == 0
                self.playbackNote = silent ? "配音音量为零" : "无法播放这段样音"
                self.showNote(self.playbackNote ?? "")
            }
        }
    }

    func stopAudition() {
        guard previewing else { return }
        audio.stopVoice()
        spokenID = nil
        soundingID = nil
        playback = nil
        previewing = false
        playbackNote = nil
    }

    func pauseTrack() {
        guard musicIndex != nil else { return }
        musicPaused.toggle()
        audio.pauseMusic(musicPaused)
    }

    func stopTrack() {
        musicIndex = nil
        musicPaused = false
        audio.playScore(nil, paths:paths, volume: prefs.musicVolume)
    }

    func previewEffect() {
        guard !isDemo,let key=index?.story.theme?.sampleEffect,let paths else { return }
        audio.playEffect(key,paths:paths,volume:prefs.effectVolume)
    }
    func previewMusic() {
        guard !isDemo,let key=index?.story.theme?.titleBgm else { return }
        audio.playScore(key,paths:paths,volume:prefs.musicVolume)
    }
    private func playPanelMusic(_ item:ReaderPanel) {
        guard !isDemo,let theme=index?.story.theme else { return }
        let track = item == .credits ? theme.creditsBgm:theme.extrasBgm
        if let track { audio.playScore(track,paths:paths,volume:prefs.musicVolume) }
    }
    private func restoreScore() {
        musicIndex = nil
        musicPaused = false
        if engine == nil { titleSound() }
        else { audio.playScore(line?.bgm, paths:paths, volume: prefs.musicVolume) }
    }

    func filePageChanged(_ value: Int) {
        filePage = value.clamped(to: 0 ... StageLayout.maxPage)
        if !isDemo, let profile {
            let number = filePage
            writer.async { try? profile.write(number, to:"file-page") }
        }
    }

    func changeMemo(_ value:String, page:Int) {
        guard let profile, (0...StageLayout.maxPage).contains(page) else { return }
        var notes=fileMemos
        notes[page]=value.clean.map { String($0.prefix(140)) }
        do {
            if !isDemo { try SaveBank(profile:profile).writeMemos(notes) }
            fileMemos=notes
            haptic()
        } catch { report(error) }
    }

    func erase(_ slot: Int) {
        guard (slot > 0 || slot == Self.quickSlot || slot == 0), slots[slot] != nil, let profile else { return }
        do {
            if !isDemo { writer.sync {}; try SaveBank(profile: profile).erase(slot) }
            slots[slot] = nil
            if slot == 0 {
                resumePrompt = false
                archivedLive = false
            }
            haptic()
        } catch { report(error) }
    }

    func rename(_ slot: Int, to name: String) {
        guard let profile, slot > 0, var saved = slots[slot] else { return }
        do {
            if !isDemo { saved = try SaveBank(profile: profile).rename(slot, label: name) }
            else { saved.label = name.clean }
            slots[slot] = saved
            haptic()
        } catch { report(error) }
    }

    func showSlots(writing: Bool) {
        classicWrite = writing && engine != nil
        show(.bookmarks)
    }

    func selectWork(_ id: String?) {
        guard !isDemo, let paths, progress == nil, !loading else { return }
        dismissPanels()
        loading = true
        cancelInsert()
        audio.stopAll()
        Task {
            defer { loading = false }
            do {
                let (updated, loaded) = try await Task.detached(priority: .userInitiated) {
                    try paths.activate(id)
                }.value
                await configure(loaded, paths: updated)
            } catch { alert = error.localizedDescription }
        }
    }

    func importPack(_ url: URL) {
        guard progress == nil, let paths, !isDemo else { return }
        stopPace()
        cancelInsert()
        audio.stopAll()
        progress = ImportProgress(fraction: 0, message: "读取资源包")
        let job = Task.detached(priority: .userInitiated) { [weak self] in
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            return try PackInstaller<SecureDigest>(paths: paths).install(url, cancelled: {
                Task.isCancelled
            }, progress: { status in
                Task { @MainActor [weak self] in
                    if self?.progress != nil { self?.progress = status }
                }
            })
        }
        importTask = job
        Task {
            defer {
                progress = nil
                importTask = nil
            }
            do {
                let (updated, library) = try await job.value
                await configure(library, paths: updated)
                showNote("已导入 \(library.availableCount) 个章节")
            } catch {
                titleSound()
                alert = error.localizedDescription
            }
        }
    }

    func cancelImport() { importTask?.cancel() }

    func requestImport() {
        expectSaveFile = false
        #if targetEnvironment(simulator)
        if let profile = InterfaceDemo.simulatorPaths {
            do { importPack(try InterfaceDemo.simulatorPack(in: profile)) }
            catch { alert = error.localizedDescription }
            return
        }
        #endif
        selectFile = true
    }

    func show(_ item: ReaderPanel) {
        guard panel != item else { return }
        stopPace()
        let last = panel
        if item == .library {
            recallGroup = (last == .chronicle && index?.recalls.isEmpty == false) ? "" : nil
        }
        panels.open(item)
        transition(from:last, to:item)
    }

    func closePanel() {
        guard let last = panel else { return }
        panels.back()
        transition(from:last, to:panel)
    }

    func dismissPanels() {
        guard let last = panel else { return }
        panels.dismiss()
        transition(from:last, to:nil)
    }

    private func transition(from previous:ReaderPanel?, to item:ReaderPanel?) {
        defer { prepareSpeech() }
        let wasEditing = previous == .settings || previous == .speakers
        let isEditing = item == .settings || item == .speakers
        if isEditing && !wasEditing { settingsOnEntry = prefs }
        if !isEditing { settingsOnEntry = nil }
        if previewing || (item != nil && item != .menu) { audio.stopVoice() }
        previewing = false
        playbackNote = nil
        if previous == .music { musicIndex = nil; musicPaused = false }
        if previous == .settings || previous == .speakers { audio.stopPreviewEffects() }
        if item == .music { stopTrack() }
        else if let item, [.chronicle,.credits,.gallery].contains(item) { playPanelMusic(item) }
        else if let previous, [.music,.chronicle,.credits,.gallery,.library,.manage,.settings,.speakers].contains(previous),
                item == nil || item == .menu {
            restoreScore()
        }
    }

    func returnHome() {
        saveAutomatic(force: true)
        guard preserveSession() else { return }
        stopPace()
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
        titleSound()
    }

    func start(_ pc: Int? = nil) {
        guard let index, preserveSession() else { return }
        do {
            var reader = try ReaderCore(index: index)
            try reader.start(at: pc ?? index.firstPC, flags: prefs.initialFlags(index.story.toggles))
            engine = reader
            recallReturn = nil
            readingMemory = false
            openPage()
        } catch { report(error) }
    }

    func beginRecall(_ item: RecallItem) {
        guard let index, preserveSession() else { return }
        do {
            var replay = try ReaderCore(index:index)
            try replay.start(recall:item.id,settings:prefs.initialFlags(index.story.toggles))
            if engine?.cursor.recall == nil {
                recallReturn = RecallReturn(panels:panels,reader:engine,live:slots[0],chapterJump:readingMemory)
            }
            recallFocus = item.id
            engine = replay
            readingMemory = true
            openPage()
        } catch { report(error) }
    }

    /// Archive the last played page. A replay opened from the menu then
    /// restores the original reading session and its complete panel stack.
    /// A replay resumed from a save can also run without a parent session.
    private func finishRecall() {
        guard let position=engine?.cursor.recall else { return }
        stopPace()
        cancelInsert()
        guard preserveSession() else {
            if engine?.finished == true, let last = engine?.trail.indices.last {
                do { try engine?.rewind(to:last); updateFrame() } catch { report(error) }
            }
            return
        }
        let parent=recallReturn
        recallReturn=nil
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
        recallGroup=index?.recalls[position.id]?.item.group ?? ""
        if let original=parent?.live {
            slots[0]=original
            if engine != nil {
                if let index { engine?.applySettings(prefs.initialFlags(index.story.toggles)) }
                openPage(restoring:original)
                audio.stopVoice()
                cancelInsert()
            } else if !isDemo, let profile {
                writer.sync {}
                do { try SaveBank(profile:profile).store(original,at:0) } catch { report(error) }
            }
            archivedLive=true
        }
        if let parent { panels=parent.panels }
        else { panels.open(.chronicle); panels.open(.library) }
        playPanelMusic(.chronicle)
        prepareSpeech()
    }

    func beginChapter(_ chapter: SceneBook) {
        guard chapter.included, let pc = index?.entries[chapter.id] else { return }
        start(pc)
        if engine != nil && panel == nil { readingMemory = true }
    }

    private func openPage(restoring save: Bookmark? = nil) {
        stopPace()
        resumePrompt = false
        panels.dismiss()
        hidden = false
        dialogueHidden = false
        updateFrame()
        subpage = max(0, save?.textPage ?? 0)
        if let id = save?.checkpoint { checkpoint = id }
        saveAutomatic(force: true)
    }

    func advance(_ choice: Int? = nil, byTimer: Bool = false) {
        if hidden { hidden = false; return }
        if insertStep != nil && panel == nil { cancelInsert(); schedule(); return }
        guard panel == nil, engine != nil, !(engine?.finished ?? true) else { return }
        if engine?.awaitingChoice == true && choice == nil { return }
        if !byTimer {
            stopPace()
            if choice == nil && !prefs.singleClick && !revealNow && !textConcealed &&
                ProcessInfo.processInfo.systemUptime < revealUntil {
                revealNow=true
                return
            }
        }
        if choice == nil && !dialogueHidden && pace != .skip && subpage + 1 < pageCount {
            subpage += 1
            revealNow=false
            updateCheckpoint()
            schedule()
            return
        }
        do {
            let selections = try engine?.next(choice:choice,preferences:prefs) ?? []
            if !selections.isEmpty {
                choiceHistory.formUnion(selections)
                selectionsDirty = true
            }
            if engine?.finished == true && engine?.cursor.recall != nil { finishRecall(); return }
            updateFrame()
            saveAutomatic(force: choice != nil || stopped)
        } catch { report(error) }
    }

    func previousPage() {
        guard !hidden else { return }
        stopPace()
        guard canGoBack else { return }
        panels.dismiss()
        if subpage > 0 {
            subpage -= 1
            revealNow = true
            updateCheckpoint()
            return
        }
        guard let last = engine?.trail.indices.last else { return }
        do {
            try engine?.rewind(to: last)
            openPage()
            seekLastPage = !stopped
        } catch { report(error) }
    }

    func rewind(_ row: Int) {
        do {
            try engine?.rewind(to: row)
            openPage()
        } catch { report(error) }
    }

    func toggleHidden() {
        guard !stopped else { return }
        stopPace()
        hidden.toggle()
    }

    func save(_ slot: Int) {
        guard slot > 0 || slot == Self.quickSlot, var snapshot = takeSnapshot(), let profile else { return }
        do {
            snapshot.label = slots[slot]?.label
            if !isDemo { try SaveBank(profile: profile).store(snapshot, at: slot) }
            slots[slot] = isDemo ? snapshot : snapshot.shortRecord
            dismissPanels()
            haptic()
            showNote(slot == Self.quickSlot ? "已快速存档" : "已写入存档 \(slot)")
        } catch { report(error) }
    }

    func load(_ slot: Int) {
        guard let entry = slots[slot], let index else { return }
        if slot != 0 && !preserveSession() { return }
        let save: Bookmark
        if isDemo || slot == 0 { save = entry }
        else if let profile, let found = SaveBank(profile: profile).read(slot) { save = found }
        else { alert = "无法打开这份存档，当前进度已保留。"; return }
        do {
            var reader = try ReaderCore(index: index)
            try reader.restore(save)
            reader.applySettings(prefs.initialFlags(index.story.toggles))
            engine = reader
            recallReturn = nil
            readingMemory = reader.cursor.recall != nil
            openPage(restoring: save)
        } catch { report(error) }
    }

    private func cancelInsert() {
        insertTask?.cancel()
        insertTask = nil
        if insertStep != nil { insertStep = nil }
    }

    /// A short sequence of original layers. No polling, decoding on the main
    /// queue or frame-count dependence. One tap skips the sequence only.
    private func beginInsert(_ line: Dialogue) {
        guard let insert = line.insert, !prefs.reducedMotion, pace != .skip else { return }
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
        guard foreground, !interrupted, !isDemo, !constrained, panel == nil, pace != .skip,
              let engine, let paths, !engine.finished, !engine.awaitingChoice else {
            audio.cancelPreload()
            return
        }
        let current = engine.current.flatMap { line -> SpeechCue? in
            let actor = line.audioIdentity
            guard prefs.effectiveVolume(actor, channel:line.voiceChannel) > 0 else { return nil }
            return SpeechCue(line:line, project:engine.index.story.projectID, language:prefs.language(for:actor))
        }
        audio.preload(engine.upcomingSpeech(prefs,limit:audio.preloadCount), current:current, paths:paths)
    }

    private func updateFrame() {
        defer { prepareSpeech() }
        cancelInsert()
        seekLastPage = false
        playbackNote = nil
        previewing = false
        page = UUID()
        revealNow = false
        revealUntil = 0
        checkpoint = UUID()
        archivedLive = false
        subpage = 0
        pageCount = 1
        pageLengths = []
        guard let line, let paths else {
            audio.stopVoice()
            stopPace()
            return
        }
        if stopped {
            stopPace()
            audio.stopVoice()
            return
        }
        recordFrameState()
        let wasRead = visited.contains(line.id)
        if !wasRead {
            visited.insert(line.id)
            dirty += 1
        }
        if pace == .skip && !prefs.skipUnread && !wasRead { stopPace() }
        if pace != .skip {
            if !isDemo {
                audio.playScore(line.bgm, paths:paths, volume: prefs.musicVolume)
                audio.playEffect(line.se, paths:paths, volume: prefs.effectVolume)
            }
            if line.voice?.clean != nil || prefs.stopOnTurn {
                play(line)
            } else if !audio.speaking {
                playback = nil
                spokenID = nil
            }
            beginInsert(line)
        } else {
            audio.stopVoice()
            playback = nil
            spokenID = nil
        }
        schedule()
    }

    func previewLine(for speaker: String) -> Dialogue? {
        if let line, line.audioIdentity == speaker, let key = line.voice,
           index?.chineseClips.contains(key) == true { return line }
        if let both = index?.line(index?.chineseSamples[speaker]) { return both }
        if let line, line.audioIdentity == speaker, line.voice != nil { return line }
        if let read = engine?.trail.reversed().compactMap({ index?.line($0.lineID) }).first(where: {
            $0.audioIdentity == speaker && $0.voice != nil
        }) { return read }
        return index?.line(index?.samples[speaker])
    }

    func play(_ sample: Dialogue, preferred: VoiceLanguage? = nil, originalPitch: Bool = false,
              reportReplay: Bool = false) {
        guard let paths else {
            if reportReplay || panel != nil {
                playbackNote = "语音目录尚未就绪"
                if panel == nil { showNote("语音目录尚未就绪") }
            }
            return
        }
        let requested = preferred ?? prefs.language(for: sample.audioIdentity)
        playback = nil
        spokenID = sample.id
        previewing = panel != nil
        playbackNote = nil
        let cue = index.flatMap { SpeechCue(line:sample, project:$0.story.projectID, language:requested) }
        if panel != nil, !isDemo, !constrained, foreground, !interrupted,
           let cue, cue.permit != nil,
           prefs.effectiveVolume(sample.audioIdentity,channel:sample.voiceChannel) > 0 {
            audio.prepareReplay(cue,paths:paths)
        }
        audio.speak(sample.voice, paths:isDemo ? nil : paths, speaker:sample.audioIdentity,
                    preference:requested, cue:cue, settings:prefs, channel:sample.voiceChannel, originalPitch:originalPitch) { [weak self] result in
            guard let self, self.spokenID == sample.id else { return }
            self.playback = result
            self.soundingID = result != nil && self.audio.speaking ? sample.id : nil
            guard sample.voice?.clean != nil else { return }
            self.describePlayback(sample, requested:requested, originalPitch:originalPitch)
            if reportReplay, let note = self.playbackNote { self.showNote(note) }
        }
    }

    private func describePlayback(_ sample: Dialogue, requested: VoiceLanguage, originalPitch: Bool) {
        if let playback {
            let shifted = prefs.pitch(for: sample.audioIdentity, language: playback.language) != 0
            if playback.language != requested {
                playbackNote = "本句暂无中文配音，已回退日语原声"
                if sample.localSpeech != nil && requested == .zh {
                    switch audio.localState {
                    case .absent: playbackNote = "未找到端侧语音模型，已播放日语原声"
                    case .invalid: playbackNote = "端侧模型校验或载入失败，已播放日语原声"
                    case .unsupported: playbackNote = "端侧合成需要 iOS 18 或更新系统，已播放日语原声"
                    case .storage: playbackNote = "空间不足，已播放日语原声"
                    case .pressure: playbackNote = "可用内存不足，已播放日语原声"
                    case .checking: playbackNote = "正在准备端侧模型，已播放日语原声"
                    case .constrained: playbackNote = "设备发热或处于低电量模式，已播放日语原声"
                    default: break
                    }
                }
            } else if shifted && !playback.usedPitchUnit && !originalPitch {
                playbackNote = "当前音频输出暂不支持调音，已使用原调"
            } else if previewing {
                let shift = String(format: "%+.1f", playback.semitones)
                playbackNote = "\(playback.language.label)  ·  \(shift) 半音"
            }
        } else if prefs.effectiveVolume(sample.audioIdentity,channel:sample.voiceChannel) == 0 {
            playbackNote = "配音音量为零"
        } else {
            playbackNote = "本句没有可播放的语音文件"
        }
    }

    func replay() {
        guard let line else { return }
        replay(line)
    }

    /// The transcript can be open while navigation is locked. Play the exact
    /// selected cue without committing a rewind or changing the current page.
    func replay(_ sample: Dialogue) {
        guard sample.voice?.clean != nil else { showNote("本句没有配音"); return }
        stopPace()
        play(sample, reportReplay:panel == nil)
    }

    func toggleAutomatic() {
        guard canRead else { return }
        if pace == .automatic { stopPace(); return }
        stopPace()
        pace = .automatic
        // Dismissing settings or a previous manual replay can leave a silent
        // current line. Resume on that very cue, without doubling live audio.
        if let line, line.voice?.clean != nil,
           !audio.speaking || spokenID != line.id {
            play(line)
        }
        schedule()
    }

    func beginSkip() {
        guard canRead else { return }
        stopPace()
        audio.stopVoice()
        cancelInsert()
        pace = .skip
        audio.cancelPreload()
        schedule()
    }

    func stopPace() {
        autoTask?.cancel()
        autoTask = nil
        if pace != .manual { pace = .manual }
    }

    func endSkip() {
        guard pace == .skip else { return }
        defer { prepareSpeech() }
        stopPace()
        if let line, let paths, !isDemo {
            audio.playScore(line.bgm, paths:paths, volume: prefs.musicVolume)
            play(line)
        }
    }

    private func schedule() {
        autoTask?.cancel()
        guard canRead, insertStep == nil, let line, pace != .manual else { return }
        let instant = pace == .skip
        let content = line.primary(in: prefs.subtitles)
        let portion = pageLengths.indices.contains(subpage) ? String(content.prefix(pageLengths[subpage])) : content
        let delay = instant ? 0.075 : prefs.seconds(for: portion)
        let gapNS = UInt64(220_000_000 / prefs.playbackRate)
        let ticket = page
        autoTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard let self, self.page == ticket else { return }
                if !instant && self.subpage + 1 >= self.pageCount {
                    await self.audio.awaitSpeech()
                    try await Task.sleep(nanoseconds:gapNS)
                }
                guard !Task.isCancelled, self.page == ticket, self.canRead,
                      self.foreground, !self.interrupted else { return }
                self.advance(byTimer: true)
            } catch { }
        }
    }

    private func saveAutomatic(force: Bool) {
        if engine?.finished == true && engine?.cursor.recall != nil { return }
        guard let profile, var snapshot = takeSnapshot() else { return }
        if let previous = slots[0], previous.checkpoint == snapshot.checkpoint { snapshot = previous }
        snapshot.automatic = true
        slots[0] = snapshot
        guard !isDemo else { return }
        let record = snapshot
        let variants: Set<String>? = hasSavedVariants ? seenVariants : nil
        let selections: Set<String>? = selectionsDirty ? choiceHistory : nil
        selectionsDirty=false
        hasSavedVariants = false
        let marks: Set<String>? = force || dirty >= 24 ? visited : nil
        if marks != nil { dirty = 0 }
        writer.async { [weak self] in
            do {
                try SaveBank(profile: profile).store(record, at: 0)
                if let variants { try profile.write(variants, to: "seen-variants") }
                if let selections { try profile.write(selections,to:"selections") }
                if let marks { try profile.write(marks, to: "visited") }
            } catch {
                Task { @MainActor [weak self] in self?.showNote("自动存档失败，请检查可用空间") }
            }
        }
    }

    func activityChanged(_ active: Bool) {
        if active {
            refreshRenderer()
            if !foreground {
                if let paths { audio.configureVoice(paths: paths) }
                readSettings(explicit: false)
            }
        }
        foreground = active
        if active && !interrupted {
            audio.resume()
            prepareSpeech()
        } else {
            stopPace()
            cancelInsert()
            releaseSpareAudio()
            audio.pause()
            settingsFile?.flushPending()
            if !transferring {
                saveAutomatic(force: true)
                writer.sync {}
            }
        }
    }

    func audioInterrupted(_ event: Notification) {
        defer { prepareSpeech() }
        guard let value = event.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: value) else { return }
        if type == .began {
            interrupted = true
            cancelInsert()
            audio.pause()
            stopPace()
        } else {
            interrupted = false
            let raw = event.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let shouldResume = AVAudioSession.InterruptionOptions(rawValue: raw).contains(.shouldResume)
            if !shouldResume { audio.stopAll() }
            if foreground { audio.resume() }
        }
    }

    func showNote(_ message: String) {
        noteTask?.cancel()
        note = message
        noteTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 2_200_000_000) } catch { return }
            self?.note = nil
        }
    }

    func report(_ error: Error) {
        stopPace()
        panels.dismiss()
        alert = error.localizedDescription
    }

    func haptic() {
        if prefs.haptics { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    }
}
