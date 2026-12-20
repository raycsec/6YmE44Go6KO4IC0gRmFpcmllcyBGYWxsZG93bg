import SwiftUI
import AVFoundation

enum ReaderPanel: String, Identifiable {
    case library, bookmarks, settings, history, speakers, menu, works, chronicle, manage, gallery, music, credits
    var id: String { rawValue }
}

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
            if let encoded = try? JSONEncoder().encode(prefs) {
                UserDefaults.standard.set(encoded, forKey: prefsKey)
            }
        }
    }

    @Published var panel: ReaderPanel?
    @Published var hidden = false
    @Published var selectFile = false
    @Published var alert: String?
    @Published private(set) var note: String?
    @Published private(set) var pace: Pace = .manual
    @Published private(set) var loading = true
    @Published private(set) var loadingMessage: String?
    @Published private(set) var progress: ImportProgress?
    @Published private(set) var playback: AudioRack.Playback?
    @Published private(set) var spokenID: String?
    @Published private(set) var playbackNote: String?
    @Published private(set) var page = UUID()
    @Published private(set) var previewing = false
    @Published private(set) var classic: ClassicSkin?
    @Published var classicWrite = false
    @Published var filePage = 0
    @Published private(set) var musicIndex: Int?
    @Published private(set) var musicPaused = false
    static let quickSlot = StageLayout.slots + 1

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
    private var profile: MediaPaths?
    private let audio = AudioRack()
    private let writer = DispatchQueue(label: "reader.checkpoint", qos: .utility)
    private var autoTask: Task<Void, Never>?
    private var noteTask: Task<Void, Never>?
    private var importTask: Task<(MediaPaths, StoryIndex), Error>?
    private var started = false
    private var interrupted = false
    private var foreground = true
    private var dirty = 0
    private var lastSavedAt: Date = .distantPast

    var line: Dialogue? { engine?.current }
    var scene: SceneBook? { engine?.scene }
    var stopped: Bool { engine?.finished == true || engine?.awaitingChoice == true }
    var canRead: Bool { engine != nil && !stopped && panel == nil && !hidden }
    var currentVoice: VoiceLanguage { prefs.language(for: line?.speaker ?? "") }

    func resetPreferences() {
        prefs = Preferences()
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
                set: { self.prefs.toggles[setting.flag] = $0 })
    }

    func launch() async {
        guard !started else { return }
        started = true
        await reload()
    }

    func reload() async {
        guard progress == nil else { return }
        loading = true
        loadingMessage = nil
        audio.stopAll()
        do {
            var selectedPaths = try MediaPaths.application()
            #if targetEnvironment(simulator)
            if let profile = InterfaceDemo.simulatorPaths { selectedPaths = profile }
            #endif
            let paths = selectedPaths
            self.paths = paths
            let sampleMode = isDemo
            let loaded = try await Task.detached(priority: .userInitiated) {
                if sampleMode { return try InterfaceDemo.sample() }
                return try paths.readStory()
            }.value
            configure(loaded, paths: paths)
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

    private func configure(_ loaded: StoryIndex, paths: MediaPaths) {
        self.paths = paths
        index = loaded
        loadingMessage = nil
        engine = nil
        hidden = false
        panel = nil
        var options = Preferences()
        if let data = UserDefaults.standard.data(forKey: prefsKey),
           let previous = try? JSONDecoder().decode(Preferences.self, from: data) {
            options = previous
        }
        options.sanitize(hasJapanese: loaded.hasJapanese)
        prefs = options
        if ProcessInfo.processInfo.arguments.contains("-ClassicDemo") {
            #if targetEnvironment(simulator)
            classic = InterfaceDemo.atlas()
            #else
            classic = ClassicSkin(theme: nil, media: nil)
            #endif
        } else if loaded.story.theme?.style == "classic" || loaded.story.theme?.style == "original" {
            classic = ClassicSkin(theme: loaded.story.theme, media: paths)
        } else {
            classic = nil
        }
        if !isDemo {
            writer.sync {}
            let saveArea = paths.saveArea(for: loaded.story.projectID)
            self.profile = saveArea
            visited = saveArea.read(Set<String>.self, from: "visited") ?? []
            slots = [:]
            let names = (try? FileManager.default.contentsOfDirectory(atPath: saveArea.storage.path)) ?? []
            for name in names where name.hasPrefix("slot-") && name.hasSuffix(".json") {
                guard let i = Int(name.dropFirst(5).dropLast(5)), (0 ... Self.quickSlot).contains(i) else { continue }
                if let item = saveArea.read(Bookmark.self, from: "slot-\(i)") { slots[i] = item }
            }
            filePage = (saveArea.read(Int.self, from: "file-page") ?? 0).clamped(to: 0 ... (StageLayout.pages-1))
        } else {
            self.profile = paths.saveArea(for: "demo")
        }
        dirty = 0
        titleSound()
    }

    private func titleSound() {
        guard !isDemo, let key = index?.story.theme?.titleBgm else { return }
        audio.playScore(paths?.backgroundTrack(key), volume: prefs.musicVolume)
    }

    func listen(_ number: Int) {
        guard let tracks = classic?.tracks, tracks.indices.contains(number), let path = paths?.backgroundTrack(tracks[number]) else { return }
        musicIndex = number
        musicPaused = false
        audio.playScore(path, volume: prefs.musicVolume)
    }

    func pauseTrack() {
        guard musicIndex != nil else { return }
        musicPaused.toggle()
        audio.pauseMusic(musicPaused)
    }

    func stopTrack() {
        musicIndex = nil
        musicPaused = false
        audio.playScore(nil, volume: prefs.musicVolume)
    }

    private func restoreScore() {
        stopTrack()
        if engine == nil { titleSound() }
        else { audio.playScore(paths?.backgroundTrack(line?.bgm), volume: prefs.musicVolume) }
    }

    func filePageChanged(_ value: Int) {
        filePage = value.clamped(to: 0 ... (StageLayout.pages - 1))
        if !isDemo { try? profile?.write(filePage, to: "file-page") }
    }

    func erase(_ slot: Int) {
        guard (1 ... StageLayout.slots).contains(slot), slots[slot] != nil, let profile else { return }
        do {
            if !isDemo { try FileManager.default.removeItem(at: profile.storage.appendingPathComponent("slot-\(slot).json")) }
            slots[slot] = nil
            haptic()
        } catch { report(error) }
    }

    func showSlots(writing: Bool) {
        classicWrite = writing && engine != nil
        show(.bookmarks)
    }

    func selectWork(_ id: String?) {
        guard !isDemo, let paths, progress == nil, !loading else { return }
        closePanel()
        loading = true
        audio.stopAll()
        Task {
            defer { loading = false }
            do {
                let (updated, loaded) = try await Task.detached(priority: .userInitiated) {
                    try paths.activate(id)
                }.value
                configure(loaded, paths: updated)
            } catch { alert = error.localizedDescription }
        }
    }

    func importPack(_ url: URL) {
        guard progress == nil, let paths, !isDemo else { return }
        stopPace()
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
                configure(library, paths: updated)
                showNote("已导入 \(library.availableCount) 个章节")
            } catch {
                titleSound()
                alert = error.localizedDescription
            }
        }
    }

    func cancelImport() { importTask?.cancel() }

    func requestImport() {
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
        stopPace()
        if panel == .music && item != .music { restoreScore() }
        if item == .music { stopTrack() }
        if item != .menu { audio.stopVoice() }
        panel = item
    }

    func closePanel() {
        if panel == .music { restoreScore() }
        if previewing { audio.stopVoice() }
        previewing = false
        playbackNote = nil
        panel = nil
    }

    func returnHome() {
        saveAutomatic(force: true)
        stopPace()
        audio.stopAll()
        hidden = false
        panel = nil
        engine = nil
        playback = nil
        spokenID = nil
        titleSound()
    }

    func start(_ pc: Int? = nil) {
        guard let index else { return }
        do {
            var reader = try ReaderCore(index: index)
            try reader.start(at: pc ?? index.firstPC, flags: prefs.initialFlags(index.story.toggles))
            engine = reader
            openPage()
        } catch { report(error) }
    }

    func beginChapter(_ chapter: SceneBook) {
        guard chapter.included, let pc = index?.entries[chapter.id] else { return }
        start(pc)
    }

    private func openPage() {
        stopPace()
        panel = nil
        hidden = false
        updateFrame()
        saveAutomatic(force: true)
    }

    func advance(_ choice: Int? = nil, byTimer: Bool = false) {
        if hidden { hidden = false; return }
        guard panel == nil, engine != nil, !(engine?.finished ?? true) else { return }
        if engine?.awaitingChoice == true && choice == nil { return }
        if !byTimer { stopPace() }
        do {
            try engine?.advance(choice: choice)
            updateFrame()
            saveAutomatic(force: choice != nil || stopped)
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
        guard (1 ... Self.quickSlot).contains(slot), let snapshot = engine?.snapshot(), let profile else { return }
        do {
            if !isDemo { try profile.write(snapshot, to: "slot-\(slot)") }
            slots[slot] = snapshot
            closePanel()
            haptic()
            showNote(slot == Self.quickSlot ? "已快速存档" : "已写入存档 \(slot)")
        } catch { report(error) }
    }

    func load(_ slot: Int) {
        guard let save = slots[slot], let index else { return }
        do {
            var reader = try ReaderCore(index: index)
            try reader.restore(save)
            engine = reader
            openPage()
        } catch { report(error) }
    }

    private func updateFrame() {
        playbackNote = nil
        previewing = false
        page = UUID()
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
        let wasRead = visited.contains(line.id)
        if !wasRead {
            visited.insert(line.id)
            dirty += 1
        }
        if pace == .skip && !prefs.skipUnread && !wasRead { stopPace() }
        if pace != .skip {
            if !isDemo {
                audio.playScore(paths.backgroundTrack(line.bgm), volume: prefs.musicVolume)
                audio.playEffect(paths.effect(line.se), volume: prefs.effectVolume)
            }
            play(line)
        } else {
            audio.stopVoice()
            playback = nil
            spokenID = nil
        }
        schedule()
    }

    func previewLine(for speaker: String) -> Dialogue? {
        if let line, line.speaker == speaker, let key = line.voice,
           index?.chineseClips.contains(key) == true { return line }
        if let both = index?.line(index?.chineseSamples[speaker]) { return both }
        if let line, line.speaker == speaker, line.voice != nil { return line }
        if let read = engine?.trail.reversed().compactMap({ index?.line($0.lineID) }).first(where: {
            $0.speaker == speaker && $0.voice != nil
        }) { return read }
        return index?.line(index?.samples[speaker])
    }

    func play(_ sample: Dialogue, preferred: VoiceLanguage? = nil, originalPitch: Bool = false) {
        guard let paths else { return }
        let requested = preferred ?? prefs.language(for: sample.speaker)
        let candidates = isDemo ? [] : paths.clips(sample.voice, preferred: requested)
        playback = audio.speak(candidates, speaker: sample.speaker, preference: requested,
                               settings: prefs, originalPitch: originalPitch)
        spokenID = sample.id
        previewing = panel != nil
        playbackNote = nil
        guard sample.voice?.clean != nil else { return }
        if let playback {
            let shifted = prefs.pitch(for: sample.speaker, language: playback.language) != 0
            if playback.language != requested {
                playbackNote = "本句暂无中文配音，已回退日语原声"
            } else if shifted && !playback.usedPitchUnit && !originalPitch {
                playbackNote = "当前音频输出暂不支持调音，已使用原调"
            } else if previewing {
                let shift = String(format: "%+.1f", playback.semitones)
                playbackNote = "\(playback.language.label)  ·  \(shift) 半音"
            }
        } else if prefs.effectiveVolume(sample.speaker) == 0 {
            playbackNote = "配音音量为零"
        } else {
            playbackNote = "本句没有可播放的语音文件"
        }
    }

    func replay() {
        guard let line else { return }
        stopPace()
        play(line)
        if let playbackNote { showNote(playbackNote) }
    }

    func toggleAutomatic() {
        guard canRead else { return }
        if pace == .automatic { stopPace(); return }
        stopPace()
        pace = .automatic
        schedule()
    }

    func beginSkip() {
        guard canRead else { return }
        stopPace()
        audio.stopVoice()
        pace = .skip
        schedule()
    }

    func stopPace() {
        autoTask?.cancel()
        autoTask = nil
        if pace != .manual { pace = .manual }
    }

    func endSkip() {
        guard pace == .skip else { return }
        stopPace()
        if let line, let paths, !isDemo {
            audio.playScore(paths.backgroundTrack(line.bgm), volume: prefs.musicVolume)
            play(line)
        }
    }

    private func schedule() {
        autoTask?.cancel()
        guard canRead, let line, pace != .manual else { return }
        let instant = pace == .skip
        let delay = instant ? 0.075 : prefs.seconds(for: line.primary(in: prefs.subtitles))
        let ticket = page
        autoTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard let self, self.page == ticket else { return }
                if !instant {
                    while self.audio.speaking {
                        try await Task.sleep(nanoseconds: 80_000_000)
                    }
                    try await Task.sleep(nanoseconds: 220_000_000)
                }
                guard !Task.isCancelled, self.page == ticket, self.canRead,
                      self.foreground, !self.interrupted else { return }
                self.advance(byTimer: true)
            } catch { }
        }
    }

    private func saveAutomatic(force: Bool) {
        guard let profile, let snapshot = engine?.snapshot() else { return }
        slots[0] = snapshot
        guard !isDemo, force || Date().timeIntervalSince(lastSavedAt) > 1.0 else { return }
        lastSavedAt = Date()
        let marks: Set<String>? = force || dirty >= 24 ? visited : nil
        if marks != nil { dirty = 0 }
        writer.async { [weak self] in
            do {
                try profile.write(snapshot, to: "slot-0")
                if let marks { try profile.write(marks, to: "visited") }
            } catch {
                Task { @MainActor [weak self] in self?.showNote("自动存档失败，请检查可用空间") }
            }
        }
    }

    func activityChanged(_ active: Bool) {
        foreground = active
        if active && !interrupted {
            audio.resume()
        } else {
            stopPace()
            audio.pause()
            saveAutomatic(force: true)
            writer.sync {}
        }
    }

    func audioInterrupted(_ event: Notification) {
        guard let value = event.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: value) else { return }
        if type == .began {
            interrupted = true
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
        panel = nil
        alert = error.localizedDescription
    }

    func haptic() {
        if prefs.haptics { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    }
}
