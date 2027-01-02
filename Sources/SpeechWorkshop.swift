import Foundation
import Combine
import CryptoKit
#if canImport(Darwin)
import Darwin
#endif
import Synchronization
#if os(iOS)
import os
import UIKit
#endif

/// One caller at a time on the speech queue. Only immutable signed app
/// resources may be opened off that queue. A synchronous framework call can
/// finish late, but cannot hold up cancellation or start more obsolete work.
@available(iOS 18.0, macOS 15.0, *)
final class VoiceLoadGate: Sendable {
    static let shared = VoiceLoadGate()
    enum Failure: Error { case cancelled, timedOut }
    private final class Delivery<T>: Sendable {
        let done = DispatchSemaphore(value:0)
        let stop = Mutex(false)
        private final class Parcel: Sendable {
            let payload: Mutex<Result<T,Error>?>
            init(_ value: sending Result<T,Error>) { payload = Mutex(value) }
        }
        private let result = Mutex<Parcel?>(nil)
        func submit(_ value:sending Result<T,Error>) {
            let parcel = Parcel(value)
            result.withLock { $0 = parcel }
            done.signal()
        }
        func take() throws -> sending T {
            let parcel = result.withLock { $0.take() }
            let outcome = parcel?.payload.withLock { $0.take() }
            guard let outcome else { throw Failure.cancelled }
            return try outcome.get()
        }
    }
    private let loader = DispatchQueue(label:"reader.local.model.open",qos:.utility,autoreleaseFrequency:.workItem)
    private let available = DispatchSemaphore(value:1)

    private func wait(_ event:DispatchSemaphore, until deadline:DispatchTime, cancelled:()->Bool) throws {
        while true {
            if cancelled() { throw Failure.cancelled }
            if .now() >= deadline { throw Failure.timedOut }
            if event.wait(timeout:min(.now() + .milliseconds(20),deadline)) == .success { return }
        }
    }

    /// Mutable imports must be held synchronously while the graph opens.
    /// They also wait for the last cancelled immutable load to drain.
    func synchronous<T>(cancelled:()->Bool, load:() throws -> T) throws -> T {
        try wait(available,until:.now() + .seconds(90),cancelled:cancelled)
        defer { available.signal() }
        guard !cancelled() else { throw Failure.cancelled }
        return try load()
    }

    func open<T>(cancelled:()->Bool, limit:DispatchTimeInterval = .seconds(90),
                 load:@escaping @Sendable (_ stopped:@Sendable ()->Bool) throws -> sending T) throws -> sending T {
        let deadline = DispatchTime.now() + limit
        try wait(available,until:deadline,cancelled:cancelled)
        guard !cancelled() else { available.signal(); throw Failure.cancelled }
        let transfer = Delivery<T>()
        // A dispatch queue hop does not inherit a synchronous task-local binding.
        let diagnostic=VoiceMemory.probe
        loader.async { [available] in
            defer { available.signal() }
            @Sendable func stopped() -> Bool { transfer.stop.withLock { $0 } || .now() >= deadline }
            guard !stopped() else { return }
            VoiceMemory.$probe.withValue(diagnostic) {
                do {
                    let completed = try load(stopped)
                    guard !stopped() else { return }
                    transfer.submit(.success(completed))
                } catch {
                    guard !stopped() else { return }
                    transfer.submit(.failure(error))
                }
            }
        }
        defer { transfer.stop.withLock { $0 = true } }
        try wait(transfer.done,until:deadline,cancelled:cancelled)
        guard !cancelled() else { throw Failure.cancelled }
        guard .now() < deadline else { throw Failure.timedOut }
        return try transfer.take()
    }
}

/// Only the settings panel subscribes. The worker emits one update per
/// verified percent and component, never one update per audio frame.
final class VoiceModelMeter: ObservableObject, @unchecked Sendable {
    enum Step: Equatable, Sendable {
        case verifying(Int)
        case opening(Int)
    }
    @Published private(set) var step: Step?
    private let tokenLock = NSLock()
    private var active: UInt64 = 0

    /// Loading can outlive a cancelled caller on the Core ML dispatch queue.
    /// A stale callback must never resurrect a completed progress bar.
    func begin() -> UInt64 {
        tokenLock.withLock { active &+= 1; return active }
    }

    func show(_ next: Step, for token: UInt64) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.tokenLock.withLock({ self.active == token }), self.step != next else { return }
            self.step = next
        }
    }

    func finish(_ token: UInt64) {
        let retired: UInt64? = tokenLock.withLock {
            guard active == token else { return nil }
            active &+= 1
            return active
        }
        guard let retired else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.tokenLock.withLock({ self.active == retired }), self.step != nil else { return }
            self.step = nil
        }
    }
}

/// The mixer only looks up completed files. This queue owns model use,
/// hashing, resampling and eviction. Only an immutable verified app package
/// can start a detached load, with single-owner delivery back to this queue.
final class SpeechWorkshop: @unchecked Sendable {
    /// A cold start gets the full cooperative budget. Once the device has
    /// delivered several takes, use a conservative upper quartile, scaled
    /// for caption length and fixed per-take cost. No personal data persists.
    struct NarrationTiming {
        private var rates:[Double] = []
        mutating func record(characters:Int,seconds:Double) {
            guard seconds.isFinite, seconds > 0, seconds <= 31, (1...96).contains(characters) else { return }
            if rates.count >= 8 { rates.removeFirst() }
            rates.append(seconds / Double(characters + 12))
        }
        func budget(characters:Int) -> Double {
            guard rates.count >= 3, (1...96).contains(characters) else { return 30 }
            let upper = rates.sorted()[rates.count*3/4]
            return min(30,max(6,2.5 + 2.4*upper*Double(characters+12)))
        }
    }

    private struct NarrationWait {
        let id: UUID
        let permit: SpeechPermit
        let cue: SpeechCue
        let stopped: @Sendable () -> Bool
        var joined: UUID? = nil
        var direct = false
        var attempted = false
        var deadline: TimeInterval
        var suspendedAt: TimeInterval?
        let progress: @Sendable (Bool) -> Void
        let stream: (@Sendable ([Float]) -> Void)?
        let validated: (@Sendable () -> Void)?
        // Resume at the interrupted cue only for the same route revision.
        var postponed: (@Sendable (SpeechCue?) -> Void)? = nil
        var ownerOnly = false
    }

    enum Availability: Equatable {
        case off, unsupported, absent, detected, checking, ready, constrained, invalid, storage, pressure, loadFailure
    }

    struct Request: Sendable {
        let cue: SpeechCue
        let key: String
        let language:String

        /// Computed only at the point of synthesis, after SHA verification.
        /// The same verified role may read both languages. Output audio still
        /// has a distinct key for every language, line and rendering profile.
        var roleVoiceKey: String? {
            guard let reference=cue.roleReference, let permit=cue.permit else { return nil }
            return Self.digest(["voice-only-r1",DialogueWeights.fingerprint,permit.project,
                                cue.actor,reference,permit.sourceSHA256])
        }

        init?(_ cue: SpeechCue) {
            guard let permit = cue.permit else { return nil }
            language = cue.language == .ja ? "ja" : "zh"
            let namespace: String
            if let reference = cue.roleReference {
                // A verified same-role source gives timbre only. It is never
                // the same-line recording and cannot identify the narrator.
                guard !cue.isNarration, cue.narrationReference == nil,
                      !cue.actor.isEmpty, cue.actor == permit.actor, cue.id == permit.id,
                      cue.take == permit.take, !permit.project.isEmpty,
                      cue.actor.caseInsensitiveCompare(EmbeddedSpeech.actor) != .orderedSame,
                      reference != cue.take, reference != ".", reference != "..",
                      (1...160).contains(reference.utf8.count),
                      reference.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
                                                  (97...122).contains($0) || [45,46,95].contains($0) }),
                      !NarrationCatalog.reservedReferences.contains(permit.sourceSHA256),
                      permit.sourceSHA256.utf8.count == 64,
                      permit.sourceSHA256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
                else { return nil }
                namespace = "role-only-r1." + language + "." + reference
            } else if cue.language == .ja {
                guard cue.isNarration, cue.actor == EmbeddedSpeech.actor,
                      cue.narrationReference == EmbeddedSpeech.key, permit.sourceSHA256 == EmbeddedSpeech.digest
                else { return nil }
                namespace = "narration-r2." + language
            } else {
                // Preserve same-line keys, including migrated PCM recordings.
                namespace = cue.isNarration ? "narration-r2." + language : "zh-r1"
            }
            self.cue = cue
            let values = [namespace, DialogueWeights.fingerprint, permit.project, cue.id, cue.actor,
                          cue.take, cue.text, permit.input, permit.sourceSHA256]
            // Keep existing recordings unless the tokenizer can differ.
            // The source caption, reference and role identities stay untouched.
            let original = permit.input
            let revised = !original.utf8.elementsEqual(original.precomposedStringWithCanonicalMapping.utf8)
                || original.unicodeScalars.contains { scalar in
                    if scalar.value <= 127 { return scalar.value == 35 }
                    switch scalar.properties.generalCategory {
                    case .decimalNumber, .letterNumber, .otherNumber: return true
                    default: return false
                    }
                }
            key = Self.digest(revised ? values + ["qwen2-text-v1"] : values)
        }

        private static func digest(_ values:[String]) -> String {
            var h = SHA256()
            for value in values {
                let bytes = Data(value.utf8)
                h.update(data: Data(String(bytes.count).utf8))
                h.update(data: Data([0]))
                h.update(data: bytes)
            }
            return h.finalize().map { String(format:"%02x", $0) }.joined()
        }
    }

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "reader.local.dialogue", qos: .utility, autoreleaseFrequency: .workItem)
    private let predictions = DispatchGroup()
    private weak var metrics: VoiceWindow?
    private let root: URL
    private let personalRoot: URL?
    private let capacity: Int
    private let lookupSharedStore: @Sendable () -> SharedModelStore?
    private let bundled: BundledDialogueModel
    private let uptime: @Sendable () -> TimeInterval

    // Protected by lock. Nothing holding the lock calls the model or the disk.
    private var availability = Availability.off {
        didSet { if oldValue != availability { queueNoticeLocked() } }
    }
    // The reader consults state before scheduling a manual replay. Once a
    // transient failure cools down, a retry must not require a page turn.
    private var retryStatusAfter: TimeInterval? {
        didSet { if oldValue != retryStatusAfter { queueNoticeLocked() } }
    }
    // The listener belongs to one reader. Coalesce configuration bursts and
    // wake once when a transient failure becomes eligible for a retry.
    private var stateListener: (@MainActor @Sendable () -> Void)?
    private var stateWake: Task<Void,Never>?
    private var stateRevision: UInt64 = 0
    private var notifying = false
    private var displayedState: Availability?

    deinit { stateWake?.cancel() }

    @MainActor func observeState(_ listener: (@MainActor @Sendable () -> Void)?) {
        locked {
            stateListener = listener
            resetNoticeLocked()
        }
    }

    private func resetNoticeLocked() {
        stateWake?.cancel()
        stateWake = nil
        stateRevision &+= 1
        displayedState = nil
        notifying = false
        queueNoticeLocked()
    }

    private func queueNoticeLocked(deadline: TimeInterval? = nil) {
        guard stateListener != nil, !notifying else { return }
        stateWake?.cancel()
        stateRevision &+= 1
        let id = stateRevision, owner = session
        notifying = deadline == nil
        let seconds = deadline.map { max(0.1, $0 - ProcessInfo.processInfo.systemUptime) } ?? 0.1
        let delay = UInt64((seconds * 1_000_000_000).rounded(.up))
        stateWake = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds:delay) } catch { return }
            self?.deliverNotice(id,owner:owner)
        }
    }

    @MainActor private func deliverNotice(_ id:UInt64, owner:UInt64) {
        let callback = locked { () -> (@MainActor @Sendable () -> Void)? in
            guard owner == session, id == stateRevision else { return nil }
            notifying = false
            stateWake = nil
            var status = availability
            if let deadline=retryStatusAfter, status == .pressure || status == .loadFailure || status == .storage {
                if ProcessInfo.processInfo.systemUptime < deadline { queueNoticeLocked(deadline:deadline) }
                else { status = .detected }
            }
            guard status != displayedState else { return nil }
            displayedState = status
            return stateListener
        }
        callback?()
    }

    private var enabled = false
    private var canDiscoverShared = false
    private var limit = SpeechOptions.maximumPreload
    private var ticket: UInt64 = 0
    private var session: UInt64 = 0
    private var boundMetricSession: UInt64 = 0
    private var wanted: Set<SpeechPermit> = []
    private var waiter: NarrationWait?
    private var narrationPaused = false
    private var loadingCue: SpeechCue?
    // One unclaimed opening per prediction. The same lock that publishes a
    // waiter transfers it to that waiter, the next packet, or nobody.
    private var pendingHead: (join:UUID, samples:[Float])?
    private var rendering: (cue:SpeechCue, ticket:UUID?)? {
        didSet { if rendering == nil { pendingHead=nil } }
    }
    private var timing = NarrationTiming()
    private var trialRevision: UInt64 = 0
    // A trial owns its audio. It does not own or cancel an in-flight model open.
    private var loadRevision: UInt64 = 0
    private var loadEpoch: VoiceEpoch { (session, loadRevision) }
    // A plain page turn may retain a wanted inference. A purge or a fresh
    // audition retires it even if the very same permit is scheduled again.
    // Read under lock without invalidating an outstanding configure() task.
    private typealias VoiceEpoch = (session:UInt64, revision:UInt64)
    private var voiceEpoch: VoiceEpoch { (session,trialRevision) }

    // Workshop -> VoiceWindow only. No callbacks while holding either lock.
    private func commitTiming(_ ms: Double, owner: VoiceEpoch, permit: SpeechPermit? = nil) {
        locked {
            guard enabled, voiceEpoch == owner else { return }
            if let permit, !wanted.contains(permit) { return }
            metrics?.recordInference(milliseconds: ms, forSession: boundMetricSession)
        }
    }
    // The synthesis queue publishes only complete, playable generations.
    // A mixer lookup checks this exact file stamp without decoding or waiting
    // on the worker. A replacement in Files must earn its own validation.
    private struct ValidatedTake: Sendable, Equatable {
        let output: VoiceCacheFiles.Signature
        let source: VoiceCacheFiles.Signature
    }
    private var validated: [URL: ValidatedTake] = [:]
    // Playback may hit while this worker is still committing a different
    // take. Record order before returning the URL. Coalesce repeated hits.
    private var playbackOrder: UInt64 = 0
    private var pendingHits: [URL:(rank:UInt64, owner:UInt64, entry:ValidatedTake)] = [:]
    private var evicting: URL?
    // Main-thread admission uses only this memory hint. A tap must recheck
    // both signatures and the current source via cached(_:candidates:paths:).
    private var replayHints: [SpeechPermit:Set<URL>] = [:]
    private var replayOwners: [URL:SpeechPermit] = [:]
    func mayReplay(_ permit:SpeechPermit) -> Bool {
        locked {
            guard enabled, availability != .absent, availability != .invalid,
                  let urls = replayHints[permit] else { return false }
            return urls.contains { validated[$0] != nil }
        }
    }

    private func removeReplayHintLocked(_ url:URL) {
        guard let owner = replayOwners.removeValue(forKey:url) else { return }
        replayHints[owner]?.remove(url)
        if replayHints[owner]?.isEmpty == true { replayHints[owner] = nil }
    }

    private func rememberReplay(_ permit:SpeechPermit, current:URL, legacy:URL,
                                source:VoiceCacheFiles.Signature, owner:UInt64) {
        locked {
            guard enabled, session == owner else { return }
            // Migration can leave two validated formats. Expiring one file
            // must not hide the other one during a model cooldown.
            for target in [current,legacy] where validated[target]?.source == source {
                removeReplayHintLocked(target)
                replayHints[permit,default:[]].insert(target)
                replayOwners[target] = permit
            }
        }
    }


    // Queue-confined, including ownership of all MLModel / AVAudioFile instances.
    private var synthesizer: AnyObject?
    private var installedRoot: URL?
    private var embeddedRoot: URL?
    private var embeddedPCM:(signature:VoiceCacheFiles.Signature, samples:[Float])?
    private var verifiedEmbedded: URL?
    private let embeddedCheck: DialogueModelInstaller.BundleCheck
    private var embeddedRetryAt: TimeInterval?
    private var embeddedRetryDelay: TimeInterval = 30
    private var embeddedRejected: Bool { embeddedRetryAt != nil }
    private var bypassedPublication: URL?
    private var sharedStore: SharedModelStore?
    private var failedGeneration: URL?
    private var unavailable: Set<String> = []
    private var counted: [URL: Int] = [:]
    private var recent: [URL] = []
    // The first write builds the disk index. Keep hits before that point on
    // the worker, bounded independently of how many files were imported.
    private var earlyHits: [URL:UInt64] = [:]
    private var hitSerial: UInt64 = 0
    private var byteCount = 0
    private var indexed = false
    // Inventory, budget sampling and maintenance run on the same serial
    // worker as the atomic writer. No directory walk on a UI or mixer queue.
    private var renderBudget = RenderFileBudget.maximum
    // Independent readers never wait behind model initialization/inference.
    private let budgetLock = NSLock()
    private var measuredLimit: Int?
    private var nextBudgetCheck: TimeInterval = 0
    private var maintenanceDue: TimeInterval?
    let modelMeter = VoiceModelMeter()
    private var pressure: VoiceMemory.Backoff?
    // Under lock, owned only by the active audition and its UI trace.
    private weak var activeTrialProbe: VoiceMemory.Probe?
    private weak var activeGenerationProbe: VoiceMemory.Probe?
    private var retryLoadAfter: TimeInterval?
    // A verified live line does not depend on its optional replay cache.
    private var retryLiveCacheAfter: TimeInterval?

    init(metrics: VoiceWindow, root: URL? = nil, capacity: Int = RenderFileBudget.maximum,
         sharedStore: (@Sendable () -> SharedModelStore?)? = nil,
         bundled: BundledDialogueModel = .application,
         uptime: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.metrics = metrics
        self.boundMetricSession = metrics.currentMetricSession
        self.uptime = uptime
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        let directory = root ?? caches ?? FileManager.default.temporaryDirectory
        self.root = directory.appendingPathComponent("OfflineDialogue", isDirectory: true)
        self.personalRoot = root?.appendingPathComponent("Support",isDirectory:true) ?? SharedModelStore.personalRoot()
        self.lookupSharedStore = sharedStore ?? { root == nil ? SharedModelStore.playbackStore() : nil }
        self.bundled = bundled
        self.embeddedCheck = DialogueModelInstaller.BundleCheck(bundled)
        self.capacity = max(0,min(capacity,RenderFileBudget.maximum))
    }

    private func locked<T>(_ f: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return f()
    }

    /// Worker only, with the lock held. Mirror the actual retry deadlines,
    /// not model objects or disk state, for the main thread. A per-file codec
    /// error needs only a brief visible notice, not a model-wide cooldown.
    private func publishStateLocked(_ value:Availability) {
        availability = value
        switch value {
        case .pressure:
            retryStatusAfter = pressure?.until
        case .loadFailure, .storage:
            retryStatusAfter = max(retryLoadAfter ?? 0,ProcessInfo.processInfo.systemUptime + 1)
        default:
            retryStatusAfter = nil
        }
    }

    var state: Availability {
        let (value,retry) = locked { (availability,retryStatusAfter) }
        switch value {
        case .pressure, .loadFailure, .storage:
            guard let retry, ProcessInfo.processInfo.systemUptime >= retry else { return value }
            return .detected
        case .constrained:
            let process = ProcessInfo.processInfo
            return process.isLowPowerModeEnabled || process.thermalState == .serious ||
                process.thermalState == .critical ? .constrained : .detected
        default:
            return value
        }
    }
    var lookahead: Int { locked { enabled ? limit : 0 } }
    // Worker-only. Publication is serialized behind the previous render.
    private var renderBook:String?
    private var desiredBook:String? // under lock, including immediate playback
    private var renderFolder:URL?
    private var rendered: URL { renderFolder ?? VoiceCacheFiles.spoken(in:root,book:nil) }
    private var models: URL { root.appendingPathComponent("Weights", isDirectory: true) }
    private func file(_ key: String, recording: URL, folder:URL? = nil) -> URL? {
        // Keep the mixer path metadata-only. Replacing an original in Files
        // invalidates its cache without hashing audio on the control queue.
        guard let stat = try? FileManager.default.attributesOfItem(atPath:recording.path),
              let size = stat[.size] as? NSNumber,
              let changed = stat[.modificationDate] as? Date,
              let inode = stat[.systemFileNumber] as? NSNumber else { return nil }
        // Invalidate audio after a processing change without reseeding the model.
        let version = [VoiceRenderProfile.cacheRevision, DialogueProsody.revision, VoiceContour.revision, key,
                       String(size.uint64Value), String(inode.uint64Value),
                       String(changed.timeIntervalSince1970.bitPattern)].joined(separator: "|")
        let versioned = SHA256.hash(data: Data(version.utf8)).map { String(format: "%02x", $0) }.joined()
        return (folder ?? rendered).appendingPathComponent(versioned + ".m4a")
    }

    private var configuredRoots:(URL,URL,URL,[URL])?
    /// True when a prior explicit request lost its owner. Retire its mixer
    /// ticket before a queued cancellation can surface as a decode error.
    @discardableResult
    func configure(options: SpeechOptions, paths: MediaPaths, resumingDemand:Bool = false) -> Bool {
        let status: Availability
        if !options.enabled { status = .off }
        else if #available(iOS 18.0, macOS 15.0, *) { status = .checking }
        else { status = .unsupported }
        let roots=(paths.documents,paths.packaged,paths.storage,paths.installed)
        let (stamp,retired,warm) = locked { () -> (UInt64,Bool,VoiceEpoch?) in
            // Rescan on the same serial queue after the in-flight render.
            // A new scope or switch still invalidates this scan by session.
            if resumingDemand, status == .checking, enabled, limit == options.lookahead,
               let configuredRoots, configuredRoots == roots, desiredBook == paths.bundledID, waiter != nil { return (session,false,nil) }
            let retired = waiter != nil
            configuredRoots=roots
            if desiredBook != paths.bundledID {
                desiredBook=paths.bundledID
                replayHints.removeAll()
                replayOwners.removeAll()
            }
            session &+= 1
            activeTrialProbe=nil
            activeGenerationProbe=nil
            boundMetricSession = metrics?.currentMetricSession ?? 0
            resetNoticeLocked()
            ticket &+= 1
            wanted.removeAll()
            waiter = nil
            loadingCue = nil
            rendering = nil
            timing = NarrationTiming()
            enabled = status == .checking
            canDiscoverShared = false
            availability = status
            limit = options.lookahead
            return (session,retired,enabled && options.autoLoad ? loadEpoch : nil)
        }
        queue.async { [weak self] in
            guard let self, self.locked({ self.session == stamp }) else { return }
            if self.renderBook != paths.bundledID {
                self.renderBook=paths.bundledID
                self.renderFolder=VoiceCacheFiles.spoken(in:self.root,book:paths.bundledID)
                self.resetRenderIndex()
            }
            self.unavailable.removeAll()
            self.failedGeneration = nil
            self.retryLoadAfter = nil
            self.retryLiveCacheAfter = nil
            self.scheduleRenderSweep(after:1)
            guard status == .checking else {
                self.unload()
                self.metrics?.clearInference()
                return
            }
            self.sharedStore = self.lookupSharedStore()
            self.embeddedRoot = self.bundled.location()
            // A protected file can become readable on foregrounding. Re-arm
            // only on configuration, never on every speculative voice line.
            if let retry = self.embeddedRetryAt, self.embeddedRoot != nil, self.uptime() >= retry {
                self.embeddedRetryAt = nil
            }
            let published = self.sharedStore?.published()
            let available = self.embeddedRoot != nil || published != nil || self.archive(in:paths) != nil
            let local = DialogueModelInstaller.installed(in: self.models)
            if let active = self.installedRoot, active != self.embeddedRoot,
               (!self.embeddedRejected && self.embeddedRoot != nil) ||
               (active != published && published != self.bypassedPublication) ||
               (published == nil && active != local) {
                self.unload()
                self.installedRoot = nil
                self.bypassedPublication = nil
            }
            if !available {
                self.unload()
                self.installedRoot = nil
                self.metrics?.clearInference()
                // Only the unshared legacy cache is owned by this app. Never
                // delete a group revision when a member removes its own archive.
                if self.sharedStore == nil && !self.bundled.required {
                    for name in [DialogueWeights.fingerprint, DialogueWeights.fingerprint + ".importing"] {
                        let owned = self.models.appendingPathComponent(name, isDirectory: true)
                        if FileManager.default.fileExists(atPath: owned.path) {
                            try? FileManager.default.removeItem(at: owned)
                        }
                    }
                }
            }
            self.locked {
                if self.session == stamp {
                    self.canDiscoverShared = self.sharedStore != nil
                    // A memory warning can arrive while this lookup is running.
                    // Its queued purge owns the start of the cooldown.
                    if available, self.availability == .pressure, self.retryStatusAfter == nil { return }
                    if available, let until=self.pressure?.until, ProcessInfo.processInfo.systemUptime < until {
                        self.publishStateLocked(.pressure)
                    } else {
                        self.availability = available ? (self.synthesizer == nil ? .detected : .ready)
                            : (self.bundled.required ? .invalid : .absent)
                    }
                }
            }
        }
        #if os(iOS)
        if #available(iOS 18.0,*), let warm {
            // Let the first frame and the current line go first. A title switch,
            // or a memory warning retires it. Auditions join the same serial load.
            DispatchQueue.main.asyncAfter(deadline:.now() + .milliseconds(450)) { [weak self] in
                guard UIApplication.shared.applicationState == .active else { return }
                self?.queue.async { [weak self] in self?.preloadModel(for:warm) }
            }
        }
        #endif
        return retired
    }

    /// Open only the immutable model, once on the existing synthesis worker.
    /// Retain it across ordinary inactivity. No audio is generated here.
    @available(iOS 18.0, macOS 15.0, *)
    private func preloadModel(for stamp:VoiceEpoch) {
        let system = ProcessInfo.processInfo
        func cancelled() -> Bool {
            locked { !enabled || loadEpoch != stamp }
        }
        guard bundled.required, embeddedRoot != nil, !embeddedRejected, synthesizer == nil,
              !system.isLowPowerModeEnabled, system.thermalState != .serious, system.thermalState != .critical,
              locked({ enabled && loadEpoch == stamp && availability == .detected && waiter == nil })
        else { return }
        let trace = VoiceMemory.Probe()
        defer {
            trace.close()
            if let reading = trace.reading {
                locked {
                    if enabled && loadEpoch == stamp {
                        metrics?.recordMemory(reading,forSession:boundMetricSession)
                    }
                }
            }
        }
        do {
            let loaded = try VoiceMemory.$probe.withValue(trace) {
                try VoiceMemory.check(admission,stage:.admission)
                let pcm = try EmbeddedSpeech.reference.flatMap {
                    try referencePCM($0,digest:EmbeddedSpeech.digest,cancelled:cancelled)
                }
                return try model(package:nil,narrator:pcm,bundledOnly:true,
                                 inspecting:{ _ in },cancelled:cancelled) != nil
            }
            guard loaded, !cancelled() else { return }
            locked {
                if enabled && loadEpoch == stamp { publishStateLocked(.ready) }
            }
        } catch {
            // A speculative failure must not suppress the first requested
            // line. Its normal admission checks run again with fresh credit.
            if !cancelled() { unload() }
        }
    }

    private func archive(in paths: MediaPaths) -> URL? {
        if let embeddedRoot, verifiedEmbedded == embeddedRoot, !embeddedRejected { return nil }
        let key = DialogueWeights.archiveName
        return paths.asset("Models/" + key, roots: [paths.documents]) ?? paths.asset(key, roots: [paths.documents])
    }

    /// A pre-recorded take in the requested language wins. For narration the sole source
    /// is its explicitly named, digest-bound reference, never a role or SFX.
    private func sources(_ cue: SpeechCue, candidates: [MediaPaths.VoiceClip], paths: MediaPaths?) -> [URL] {
        if cue.rejected != nil {
            // Recheck every eligible layer, including order, before touching
            // the reference, serving a cache hit, or generating a replacement.
            guard let paths, cue.canRetryRecording, cue.recordingStillRejected(in:paths) else { return [] }
        } else if candidates.contains(where: { $0.language == cue.language }) { return [] }
        if cue.isNarration {
            guard let key = cue.narrationReference else { return [] }
            if bundled.required && key != EmbeddedSpeech.key { return [] }
            if key == EmbeddedSpeech.key {
                guard bundled.required, cue.actor == EmbeddedSpeech.actor,
                      cue.permit?.sourceSHA256 == EmbeddedSpeech.digest else { return [] }
                return EmbeddedSpeech.reference.map { [$0] } ?? []
            }
            return paths?.asset("Voice/zh/" + key + ".m4a").map { [$0] } ?? []
        }
        if let key = cue.roleReference {
            // Source verification and the per-speaker cache both enforce
            // the permit's digest. A matched voice is never used as dialogue.
            return paths?.roleClips(key).map(\.url) ?? []
        }
        return candidates.compactMap { $0.language == .ja ? $0.url : nil }
    }

    /// The control queue never waits for synthesis. Only play a cached result if
    /// this exact line still opts in and no imported/bundled recording supersedes it.
    func cached(_ cue: SpeechCue?, candidates: [MediaPaths.VoiceClip], paths: MediaPaths? = nil,
                holding use: VoiceRenderUse? = nil) -> URL? {
        guard let cue, let request = Request(cue),
              let owner = locked({ enabled && desiredBook == paths?.bundledID && availability != .absent && availability != .invalid ? session : nil })
        else { return nil }
        let folder=VoiceCacheFiles.spoken(in:root,book:paths?.bundledID)
        for take in sources(cue,candidates:candidates,paths:paths) {
            if let ready=cached(request,recording:take,owner:owner,folder:folder,holding:use) { return ready }
        }
        return nil
    }

    private func cached(_ request:Request, recording take:URL, owner:UInt64, folder:URL, holding use:VoiceRenderUse?) -> URL? {
        guard let url=file(request.key,recording:take,folder:folder) else { return nil }
        for clip in [url, Self.legacy(url)] {
            guard let stat = VoiceCacheFiles.Signature(clip),
                  let original = VoiceCacheFiles.Signature(reference:take) else { continue }
            let entry = ValidatedTake(output:stat,source:original)
            guard let schedule = locked({ () -> Bool? in
                guard enabled, session == owner, availability != .absent, availability != .invalid,
                      validated[clip] == entry, evicting != clip,
                      use?.acquire(clip) != false else { return nil }
                let first = pendingHits.isEmpty
                playbackOrder &+= 1
                pendingHits[clip] = (playbackOrder,owner,entry)
                return first
            }) else { continue }
            if schedule { queue.async { [weak self] in _ = self?.applyPlaybackHits() } }
            return clip
        }
        return nil
    }

    /// The first page or a direct jump may not have been prefetched. Narration
    /// and named lines without original dialogue have no same-line fallback.
    /// A turn cancels the voice ticket, leaving no late playback on the next page.
    func resolveNarration(_ cue: SpeechCue, paths: MediaPaths,
                          stopped: @escaping @Sendable () -> Bool,
                          stream: (@Sendable ([Float]) -> Void)? = nil,
                          validated: (@Sendable () -> Void)? = nil,
                          onMixerHead: (@Sendable ([Float]) -> Void)? = nil,
                          progress: @escaping @Sendable (Bool) -> Void = { _ in },
                          completion: @escaping @Sendable () -> Void) {
        guard cue.requiresSynthesis || cue.language == .zh, let permit = cue.permit, let request = Request(cue),
              let stamp = locked({ () -> VoiceEpoch? in
                  guard enabled, canDiscoverShared || (availability != .invalid && availability != .absent)
                  else { return nil }
                  return voiceEpoch
              }) else { completion(); return }
        let id = UUID()
        let start = uptime()
        progress(false)
        // Pause may discard prefetches at any time. Publish the explicit
        // permit and its listener together, with callbacks outside the lock.
        // A stop, cache clear or model change during the callback retires
        // this request. A pause alone leaves the voice epoch unchanged.
        guard !stopped(), let alreadyRunning = locked({ () -> Bool? in
            guard enabled, voiceEpoch == stamp,
                  canDiscoverShared || (availability != .invalid && availability != .absent)
            else { return nil }
            wanted.insert(permit)
            let deadline = start + timing.budget(characters:permit.input.count)
            let postponed = waiter?.postponed
            waiter = NarrationWait(id:id,permit:permit,cue:cue,stopped:stopped,deadline:deadline,
                                   suspendedAt:narrationPaused ? start : nil,progress:progress,
                                   stream:stream,validated:validated,postponed:postponed)
            guard rendering?.cue == cue else { return false }
            // A prediction with no listener can satisfy the first matching
            // demand. A later replay is a fresh ticket, not the previous one.
            if rendering?.ticket == nil { rendering?.ticket = id }
            return true
        }) else { completion(); return }
        if alreadyRunning && !stopped() {
            progress(true)
            // Called on the serial mixer. Offer a complete held head in this
            // turn, ahead of all later packets and validation queued there.
            // Do not claim if progress() retired or replaced this request.
            if let onMixerHead, stream != nil, validated != nil, !stopped(),
               let head = locked({ () -> [Float]? in
                   guard enabled, voiceEpoch == stamp, !narrationPaused,
                         let live=waiter, live.id == id, live.joined == nil, !live.direct,
                         rendering?.cue == cue, rendering?.ticket == id, wanted.contains(permit),
                         uptime() <= live.deadline, let ready=pendingHead else { return nil }
                   pendingHead=nil
                   waiter?.joined=ready.join
                   return ready.samples
               }) {
                onMixerHead(head)
            }
        }
        // The owner and an interrupted prefetch hand off within the same
        // group. A diagnostics drain cannot observe a gap between them.
        queue.async(group:predictions) { [weak self] in
            defer {
                let owner = self?.locked { () -> NarrationWait? in
                    guard self?.waiter?.id == id else { return nil }
                    defer { self?.waiter = nil }
                    return self?.waiter
                }
                completion()
                if let owner { owner.postponed?(owner.attempted ? owner.cue : nil) }
            }
            // Streaming owns this line even if its later cache write failed.
            guard let self, !stopped(), self.locked({ self.waiter?.id == id && self.waiter?.attempted == false }),
                  self.sessionIsCurrent(stamp, permit:permit), self.discoverPublished(for:stamp) else { return }
            // Even during model cooldown this explicit request may be able to
            // verify a small persisted take. generate() checks pressure before
            // loading the model or migrating a legacy recording.
            if #available(iOS 18.0, macOS 15.0, *) {
                self.generate(request, paths:paths, session:stamp, stopped:{
                    stopped() || self.locked({ self.waiter?.id != id })
                })
            }
        }
    }

    /// Ordered with the mixer pause/resume commands. A completed take may
    /// remain parked in the mixer but a pause cannot consume the user's wait.
    func setNarrationPaused(_ paused:Bool) {
        locked {
            guard paused != narrationPaused else { return }
            narrationPaused = paused
            guard var request = waiter else { return }
            let now = uptime()
            if paused {
                request.suspendedAt = now
            } else if let from = request.suspendedAt {
                request.deadline += max(0,now-from)
                request.suspendedAt = nil
            }
            waiter = request
        }
    }

    /// Only acknowledge a real playback start following an uncached request.
    /// Pauses, queue cancels, pre-recorded imports and failed starts are excluded.
    func recordNarrationStart(_ cue:SpeechCue, after seconds:TimeInterval) {
        guard let permit = cue.permit else { return }
        locked {
            if enabled, wanted.contains(permit) {
                timing.record(characters:permit.input.count,seconds:seconds)
                // The mixer reports a real start for this ticket. Its first
                // sound budget no longer limits a valid, still playing tail.
                if let live = waiter, live.cue == cue, live.stream != nil,
                   live.direct || live.joined != nil, rendering?.ticket == live.id,
                   seconds.isFinite, (0...31).contains(seconds) {
                    waiter?.deadline = .infinity
                }
            }
        }
    }

    private func sessionIsCurrent(_ stamp: VoiceEpoch, permit: SpeechPermit) -> Bool {
        var stopped: (@Sendable () -> Bool)?
        let current = locked {
            guard enabled, voiceEpoch == stamp, wanted.contains(permit) else { return false }
            if let waiter, waiter.permit == permit {
                // A prediction which acquired a listener must also retire
                // when a packaged take replaces the listener's voice ticket.
                if waiter.ownerOnly { stopped = waiter.stopped }
                return (waiter.suspendedAt ?? uptime()) <= waiter.deadline
            }
            // A still-wanted future cue yields to a distinct explicit demand.
            return waiter == nil || waiter?.permit.project != permit.project || waiter?.attempted == true
        }
        return current && stopped?() != true
    }

    func cancel(purge: Bool, memoryWarning: Bool = false, preservingDemand:Bool = false) {
        var interrupted: VoiceMemory.Probe?
        var generation: (VoiceMemory.Probe, UInt64, UInt64)?
        locked {
            if memoryWarning {
                loadRevision &+= 1
                interrupted=activeTrialProbe
                if let activeGenerationProbe {
                    generation=(activeGenerationProbe,session,boundMetricSession)
                }
            }
            ticket &+= 1
            // Retire speculative work, but keep the explicit request's
            // listener and validation callback through an output pause.
            if preservingDemand, !memoryWarning, let waiter {
                wanted=[waiter.permit]
                return
            }
            // The explicit request can still be inside progress(false),
            // before it has published its waiter. A lock-screen prefetch
            // purge must preserve its epoch in that window too.
            if purge && (!preservingDemand || memoryWarning) { trialRevision &+= 1 }
            loadingCue = nil
            rendering = nil
            wanted.removeAll()
            waiter = nil
            if memoryWarning && enabled && availability != .invalid && availability != .absent {
                availability = .pressure
                retryStatusAfter = nil
            }
        }
        interrupted?.warning()
        if let (worker,scope,owner)=generation {
            // A warning retires the request before its usual metrics commit.
            // Attribute this event to the old owner, never a new book.
            worker.warning()
            if let report=worker.reading,report.reason != nil {
                locked {
                    if enabled,session == scope { metrics?.recordMemory(report,forSession:owner) }
                }
            }
        }
        if purge {
            queue.async { [weak self] in
                // A page change or background transition cancels audio work.
                // Retain a verified bundled model, but release private imports
                // before a replacement and always honor a memory warning.
                if let self, memoryWarning || self.installedRoot != self.embeddedRoot ||
                   self.verifiedEmbedded == nil || self.embeddedRejected {
                    self.unload()
                    self.locked {
                        if self.availability == .ready { self.publishStateLocked(.detected) }
                    }
                }
                if memoryWarning, let self {
                    self.pressure = .init(at:ProcessInfo.processInfo.systemUptime,warning:true)
                    _ = self.diskLimit(warning:true)
                    self.scheduleRenderSweep(after:0.2)
                    self.locked {
                        if self.availability == .pressure { self.publishStateLocked(.pressure) }
                    }
                }
            }
        }
    }

    private func resetRenderIndex() {
        counted.removeAll()
        locked {
            validated.removeAll()
            pendingHits.removeAll()
            replayHints.removeAll()
            replayOwners.removeAll()
        }
        recent.removeAll()
        earlyHits.removeAll()
        hitSerial = 0
        indexed = false
        byteCount = 0
    }

    func storageUsage() async -> SpeechStorageReport {
        let usageBook = locked { desiredBook }
        let limit = budgetLock.withLock { measuredLimit }
        let worker = Task.detached(priority: .userInitiated) { [root, personalRoot, capacity] in
            let shared = SharedModelStore.application()?.published() != nil
            var report = VoiceCacheFiles.storage(cache:root,personal:personalRoot,shared:shared,clear:[],book:usageBook)
            report.renderLimit = limit ?? Self.availableBudget(root:root,capacity:capacity)
            return report
        }
        return await withTaskCancellationHandler {
            await worker.value
        } onCancel: { worker.cancel() }
    }

    func storage(clear:Set<SpeechStorageKind>) async -> SpeechStorageReport {
        let owner=locked { desiredBook }
        if !clear.isEmpty { cancel(purge:true) }
        return await withCheckedContinuation { reply in
            queue.async { [self] in
                guard renderBook == owner, locked({ desiredBook == owner }) else {
                    reply.resume(returning:SpeechStorageReport(busy:true))
                    return
                }
                let shared = SharedModelStore.application()?.published() != nil
                var report = VoiceCacheFiles.storage(cache:root,personal:personalRoot,shared:shared,clear:clear,book:renderBook)
                report.renderLimit = diskLimit()
                if !report.busy {
                    if clear.contains(.renders) {
                        retryLiveCacheAfter = nil
                        resetRenderIndex()
                        metrics?.clearInference()
                    }
                    if clear.contains(.models) {
                        installedRoot = nil
                        unavailable.removeAll()
                        failedGeneration = nil
                        retryLoadAfter = nil
                    }
                }
                reply.resume(returning:report)
            }
        }
    }

    /// Advancing by one page should not kill the previous page's first prediction.
    /// Keep an in-flight result only if the corresponding line is still wanted.
    func schedule(_ future: [SpeechCue], current: SpeechCue?, paths: MediaPaths) {
        let depth = min(lookahead, SpeechOptions.maximumPreload)
        guard depth > 0 else { return }
        // Spend the small lookahead budget on distinct, eligible future
        // requests. An active take never consumes a speculative slot.
        var work: [SpeechCue] = []
        for cue in future where cue.permit != nil && cue != current {
            guard !work.contains(cue) else { continue }
            work.append(cue)
            if work.count == depth { break }
        }
        if let current, current.permit != nil {
            work.insert(current, at:0)
        }
        let rev = locked { () -> (UInt64, UInt64) in
            ticket &+= 1
            wanted = Set(work.compactMap(\.permit))
            // A muted in-flight line can be absent from the new preview.
            // Only its owner can retire this explicit request.
            if let waiter {
                self.waiter?.ownerOnly = !wanted.contains(waiter.permit)
                wanted.insert(waiter.permit)
            }
            if let loadingCue, !work.contains(loadingCue), waiter?.cue != loadingCue {
                self.loadingCue = nil
            }
            // A page turn schedules the new current line just after play().
            // Keep its permission, but do not enqueue a second render behind
            // a matching prediction or explicit request already in flight.
            if let current, work.first == current,
               loadingCue == current || rendering?.cue == current || waiter?.cue == current {
                work.removeFirst()
            }
            return (session, ticket)
        }
        guard locked({ canDiscoverShared || (availability != .absent && availability != .invalid) }) else { return }
        enqueue(work[...], revision: rev, paths:paths)
    }

    /// Both direct playback and prefetch may encounter a newly published
    /// shared model. Never hash the same broken revision on every request.
    /// This runs on the worker, never on the playback or UI queues.
    private func discoverPublished(for stamp:VoiceEpoch) -> Bool {
        let status=state
        guard status == .absent || status == .invalid else { return true }
        guard let published=sharedStore?.published(), published != failedGeneration else { return false }
        unload()
        installedRoot=nil
        failedGeneration=nil
        unavailable.removeAll()
        return locked {
            guard enabled, voiceEpoch == stamp else { return false }
            availability = .detected
            return true
        }
    }

    /// Yield between lines. A pending request for the *current* narration can
    /// now use the first completed take before any speculative lines start.
    private func enqueue(_ plan: ArraySlice<SpeechCue>, revision rev:(UInt64,UInt64), paths:MediaPaths) {
        guard let cue = plan.first else { return }
        // A new plan can also arrive while the explicit request is running.
        // Never retry its consumed cue merely because the AAC write failed.
        if locked({
            guard ticket == rev.1, session == rev.0, let live = waiter,
                  cue.permit?.project == live.permit.project else { return false }
            waiter?.postponed = { [weak self] consumed in
                let rest = plan.filter { $0 != consumed }
                self?.enqueue(rest[...], revision:rev, paths:paths)
            }
            return true
        }) { return }
        queue.async(group:predictions) { [weak self] in
            guard let self, let stamp = self.locked({
                self.ticket == rev.1 && self.session == rev.0 && self.enabled ? self.voiceEpoch : nil
            }) else { return }
            guard self.discoverPublished(for:stamp) else { return }
            if let until=self.pressure?.until, ProcessInfo.processInfo.systemUptime < until {
                self.locked { if self.voiceEpoch == stamp { self.publishStateLocked(.pressure) } }
                return
            }
            if #available(iOS 18.0, macOS 15.0, *) {
                // A prediction can be loading its model when the mixer
                // requests this cue. The ticket may have consumed that render
                // before this queued copy runs, even if AAC failed to save.
                if let request = Request(cue),
                   self.locked({
                       guard self.voiceEpoch == stamp, self.enabled, self.ticket == rev.1,
                             self.waiter?.cue != cue || self.waiter?.attempted != true else { return false }
                       self.loadingCue = cue
                       return true
                   }) {
                    defer { self.locked { self.loadingCue = nil } }
                    autoreleasepool { self.generate(request, paths: paths, session: stamp) }
                }
                guard self.locked({ self.ticket == rev.1 && self.session == rev.0 }) else { return }
                let interrupted = self.locked {
                    guard let live = self.waiter, !live.attempted, live.permit != cue.permit else { return false }
                    return live.permit.project == cue.permit?.project
                }
                if interrupted {
                    self.enqueue(plan, revision:rev, paths:paths)
                    return
                }
                self.enqueue(plan.dropFirst(), revision:rev, paths:paths)
            }
        }
    }

    private func unload() {
        synthesizer = nil
        embeddedPCM = nil
        locked { timing = NarrationTiming() }
    }

    // This is only an early screen. LocalMandarin repeats it with the
    // actual verified source after any fallback or publication change.
    private var admission:VoiceMemory.Phase {
        VoiceMemory.admission(resident:synthesizer != nil,
                              immutable:bundled.required && embeddedRoot != nil && !embeddedRejected)
    }

    /// An explicit request takes priority over speculative work. Reclaim
    /// only in-memory copies before refusing the request. The regular check
    /// below always asks the OS again, even if no allocations were released.
    @available(iOS 18.0,macOS 15.0,*)
    private func trimForAdmission(_ phase:VoiceMemory.Phase) {
        let target=max(phase.rawValue,synthesizer == nil ? VoiceMemory.Phase.cold.rawValue : 0)
        guard let bytes=VoiceMemory.available,bytes < target*VoiceMemory.mib else { return }
        autoreleasepool {
            metrics?.cancel(purge:true)
            (synthesizer as? LocalMandarin)?.releaseOptionalGraphs()
            #if os(iOS)
            VoiceCacheRelief.trim()
            #endif
        }
    }

    /// Bound memory even for a long lossless reference. Keep no compressed
    /// audio buffers alive while the speech model is opening.
    private static func verify(_ url:URL, digest:String, stamp:VoiceCacheFiles.Signature,
                               cancelled:() -> Bool) throws -> Bool {
        guard !cancelled(), VoiceCacheFiles.Signature(reference:url)==stamp else { return false }
        let file = try FileHandle(forReadingFrom:url)
        defer { try? file.close() }
        var hash = SHA256()
        var left = stamp.size
        while left > 0 {
            guard !cancelled() else { return false }
            let count = try autoreleasepool { () throws -> Int in
                guard let chunk=try file.read(upToCount:min(left,131_072)) else { return 0 }
                hash.update(data:chunk)
                return chunk.count
            }
            guard count > 0 else { return false }
            left -= count
        }
        guard (try file.read(upToCount:1))?.isEmpty != false, !cancelled(),
              VoiceCacheFiles.Signature(reference:url)==stamp else { return false }
        return hash.finalize().map { String(format:"%02x",$0) }.joined() == digest
    }

    /// A user override can have the right filename but the wrong voice.
    /// Only fall through to URLs returned by the same Japanese clip lookup.
    /// Leave the last candidate to the usual lazy verification path.
    private func selectedSource(_ inputs:[URL], digest:String, cancelled:()->Bool)
        -> (URL,VoiceCacheFiles.Signature,Bool)? {
        for (i,url) in inputs.enumerated() {
            guard !cancelled() else { return nil }
            guard let stamp=VoiceCacheFiles.Signature(reference:url) else { continue }
            if i+1 == inputs.count { return (url,stamp,false) }
            if (try? Self.verify(url,digest:digest,stamp:stamp,cancelled:cancelled)) == true {
                return (url,stamp,true)
            }
        }
        return nil
    }

    /// A single immutable decoded copy of the signed narrator reference.
    /// Cache neither a character take nor the result of a generated audition.
    @available(iOS 18.0, macOS 15.0, *)
    private func referencePCM(_ url:URL,digest:String,expected:VoiceCacheFiles.Signature?=nil,
                              verified:Bool = false, cancelled:()->Bool) throws -> [Float]? {
        guard !cancelled(), let stamp=VoiceCacheFiles.Signature(reference:url),
              expected == nil || expected == stamp else { return nil }
        let fixed=bundled.required && digest==EmbeddedSpeech.digest && url==EmbeddedSpeech.reference
        if fixed,let previous=embeddedPCM,previous.signature==stamp { return previous.samples }
        let pcm:[Float]
        do {
            if !verified || expected == nil {
                guard try Self.verify(url,digest:digest,stamp:stamp,cancelled:cancelled) else { return nil }
            }
            guard !cancelled() else { return nil }
            pcm=try autoreleasepool { try LocalMandarin.mono24k(url,protectReference:true) }
        } catch VoiceMemory.Issue.pressure {
            // A shortfall is recoverable and must not mark a reference bad.
            throw VoiceMemory.Issue.pressure
        } catch { return nil }
        // AVAudioFile reopens the URL after hashing. A replacement during
        // that window must never populate the narrator or speaker-vector LRU.
        guard !cancelled(), VoiceCacheFiles.Signature(reference:url)==stamp else { return nil }
        if fixed {
            embeddedPCM=(stamp,pcm)
        }
        return pcm
    }

    @available(iOS 18.0, macOS 15.0, *)
    private func reusable(_ url:URL, stamp:VoiceCacheFiles.Signature, source:VoiceCacheFiles.Signature,
                          cancelled:()->Bool) -> Bool {
        guard !cancelled() else { return false }
        let entry = ValidatedTake(output:stamp,source:source)
        if locked({ validated[url] != entry }) {
            do { try VoiceCacheAAC.validate(url,cancelled:cancelled) }
            catch { return false }
            guard !cancelled(), VoiceCacheFiles.Signature(url) == stamp else { return false }
            locked { validated[url] = entry }
        }
        remember(url,size:stamp.size)
        return true
    }

    /// A damaged AAC must never hide an earlier good render. Keep this
    /// exact PCM generation playable even if migration cannot run or fails.
    private func checkedLegacy(_ url:URL, source:VoiceCacheFiles.Signature,
                               cancelled:()->Bool) -> (VoiceCacheFiles.Signature,[Float])? {
        guard !cancelled(), let stamp=VoiceCacheFiles.Signature(url),
              let samples=try? VoiceCacheFiles.legacyPCM(url),
              !cancelled(), VoiceCacheFiles.Signature(url)==stamp else { return nil }
        locked { validated[url]=ValidatedTake(output:stamp,source:source) }
        remember(url,size:stamp.size)
        return (stamp,samples)
    }

    private static func legacy(_ url:URL) -> URL {
        url.deletingPathExtension().appendingPathExtension("wav")
    }

    /// The preview and the reader share one serially-owned model instance.
    /// Reusing its weights does not imply reusing any generated recording.
    @available(iOS 18.0, macOS 15.0, *)
    private func model(package:URL?,narrator:[Float]? = nil,bundledOnly:Bool = false,
                       inspecting:(URL?)->Void,cancelled:()->Bool) throws -> LocalMandarin? {
        if let ready = synthesizer as? LocalMandarin {
            // A verified private model may be serving in place of a damaged
            // shared generation. Recheck only the inexpensive published path.
            guard let bypassedPublication, sharedStore?.published() != bypassedPublication else {
                return ready
            }
            unload()
            installedRoot = nil
        }
        bypassedPublication = nil
        let meter = modelMeter
        let token = meter.begin()
        defer { meter.finish(token) }
        let opening: @Sendable (Int) -> Void = { meter.show(.opening($0), for:token) }
        // The sealed app bundle cannot change during this process. Verify it
        // once on the worker even after a memory warning. Never copy the
        // 1.8 GB tree into Caches or Application Support.
        var base: URL?
        if let embeddedRoot, !embeddedRejected {
            if verifiedEmbedded == embeddedRoot {
                base = embeddedRoot
            } else {
                let verified: Bool
                try VoiceMemory.check(.running,reserving:1 << 20,stage:.verification)
                do {
                    VoiceMemory.probe?.verification(start:true)
                    defer { VoiceMemory.probe?.verification(start:false) }
                    let total = max(1, DialogueModelInstaller.archiveSize)
                    var percent = -1
                    let record: DialogueModelInstaller.Progress = { _, bytes in
                        let next = min(100, max(0,bytes) * 100 / total)
                        guard next > percent else { return }
                        percent = next
                        meter.show(.verifying(next), for:token)
                    }
                    verified = try autoreleasepool {
                        try DialogueModelInstaller.verified(embeddedRoot,resuming:embeddedCheck,
                                                          progress:record,cancelled:cancelled)
                    }
                } catch DialogueModelInstaller.Failure.cancelled { throw DialogueModelInstaller.Failure.cancelled }
                catch { verified = false }
                // A completed check belongs to this immutable app bundle. Losing the
                // requesting ticket after return must still prevent model startup.
                if verified { verifiedEmbedded = embeddedRoot }
                guard !cancelled() else { throw DialogueModelInstaller.Failure.cancelled }
                if verified {
                    embeddedRetryDelay = 30
                    base = embeddedRoot
                } else {
                    embeddedRetryAt = uptime() + embeddedRetryDelay
                    embeddedRetryDelay = min(300,embeddedRetryDelay * 2)
                }
            }
        }
        // A private cache may have been evicted or changed while the model
        // was unloaded. Only a signed app bundle can reuse prior verification.
        if base == nil && bundledOnly { return nil }
        if base == nil {
            var snapshot:URL?
            base = try DialogueModelInstaller.prepare(
                archive:package,local:models,shared:sharedStore,personalRoot:personalRoot,
                inspecting:{ root in snapshot = root; inspecting(root) },cancelled:cancelled)
            if let snapshot, let base, snapshot.deletingLastPathComponent() != base.deletingLastPathComponent() {
                bypassedPublication = snapshot
            }
        }
        if base == nil && bundled.required { throw DialogueModelInstaller.Failure.digest }
        guard let base else { return nil }
        installedRoot = base
        guard !cancelled() else { throw DialogueModelInstaller.Failure.cancelled }
        let ready:LocalMandarin
        opening(1)
        do {
            if bundled.required && base == verifiedEmbedded && base == embeddedRoot {
                // A sealed model can safely reopen the encoder after a purge.
                // Do not hold both the speaker graph and the talker during a
                // cold narrator start. Never capture a request in this loader.
                let deferred: LocalMandarin.SpeakerLoader = { [base] stop in
                    do {
                        return try VoiceLoadGate.shared.open(cancelled:stop) { _ in
                            try VoiceMemory.check(.speaker,stage:.encoder)
                            return try MandarinSpeaker(base:base)
                        }
                    } catch VoiceLoadGate.Failure.cancelled {
                        throw LocalMandarin.Issue.cancelled
                    }
                }
                ready = try VoiceLoadGate.shared.open(cancelled:cancelled) { stopped in
                    try LocalMandarin(root:base,deferredSpeaker:deferred,primeNarrator:narrator,opening:opening,cancelled:stopped)
                }
            } else {
                ready = try VoiceLoadGate.shared.synchronous(cancelled:cancelled) {
                    try LocalMandarin(root:base,opening:opening,cancelled:cancelled)
                }
            }
        } catch VoiceLoadGate.Failure.cancelled {
            throw LocalMandarin.Issue.cancelled
        }
        // Do not retain a completed late load after a jump or a pressure signal.
        guard !cancelled() else { throw LocalMandarin.Issue.cancelled }
        synthesizer = ready
        retryLoadAfter = nil
        return ready
    }

    /// This path intentionally bypasses every playback cache and voice import.
    /// Success transfers ownership of one verified temporary file to the mixer.
    func makeTrial(paths:MediaPaths, stopped:@escaping @Sendable () -> Bool,
                   stream:(@Sendable ([Float]) -> Void)? = nil,
                   watch:TrialWatch? = nil,
                   progress:@escaping @Sendable (VoiceTrialState) -> Void,
                   completion:@escaping @Sendable (Result<VoiceTrialClip,VoiceTrialFailure>) -> Void) {
        guard #available(iOS 18.0,macOS 15.0,*) else { completion(.failure(.unsupported)); return }
        guard !stopped() else { completion(.failure(.cancelled)); return }
        guard let token = locked({ () -> (UInt64,UInt64)? in
            guard enabled else { return nil }
            trialRevision &+= 1
            ticket &+= 1
            wanted.removeAll()
            waiter = nil
            loadingCue = nil
            rendering = nil
            activeTrialProbe=watch?.memory
            activeGenerationProbe=nil
            return (session,trialRevision)
        }) else { completion(.failure(.disabled)); return }
        let deadline = ProcessInfo.processInfo.systemUptime + 90
        progress(.queued)
        watch?.mark(.enqueued)
        queue.async { [weak self] in
            watch?.mark(.worker)
            guard let self else { completion(.failure(.cancelled)); return }
            defer {
                self.locked {
                    if self.activeTrialProbe === watch?.memory { self.activeTrialProbe=nil }
                }
            }
            func current() -> Bool {
                !stopped() && self.locked {
                    self.enabled && self.session == token.0 && self.trialRevision == token.1
                }
            }
            func cancelled() -> Bool { !current() || ProcessInfo.processInfo.systemUptime >= deadline }
            func report(_ status:Availability) {
                self.locked {
                    if self.session == token.0 && self.trialRevision == token.1 { self.publishStateLocked(status) }
                }
            }
            func fail(_ reason:VoiceTrialFailure) {
                if !current() { completion(.failure(.cancelled)) }
                else if ProcessInfo.processInfo.systemUptime >= deadline { completion(.failure(.timeout)) }
                else { completion(.failure(reason)) }
            }
            guard !cancelled() else { fail(.cancelled); return }
            let process = ProcessInfo.processInfo
            let phase=self.admission
            let memory=watch?.memory ?? VoiceMemory.Probe()
            self.trimForAdmission(phase)
            if let pressure=self.pressure {
                let available=VoiceMemory.available
                let blocked=VoiceMemory.$probe.withValue(memory) {
                    pressure.blocks(at:process.systemUptime,manual:true,available:available,phase:phase)
                }
                if blocked {
                    let minimum=VoiceMemory.$probe.withValue(memory) { VoiceMemory.floor(phase) }
                    let low=available.map { $0<minimum } ?? false
                    memory.sample(.admission,available:available,required:minimum,
                                  estimate:phase.rawValue*VoiceMemory.mib,reason:low ? .budget:.cooldown)
                    fail(.memory)
                    return
                }
            }
            guard !process.isLowPowerModeEnabled, process.thermalState != .serious,
                  process.thermalState != .critical else { fail(.constrained); return }
            let package = self.archive(in:paths)
            guard self.embeddedRoot != nil || package != nil || self.sharedStore?.published() != nil else {
                report(self.bundled.required ? .invalid : .absent)
                fail(self.bundled.required ? .damaged : .absent)
                return
            }
            if self.synthesizer == nil { progress(.checking) }
            guard let source=VoiceTrial.reference else { fail(.reference); return }
            var inspected:URL?
            do {
                let decoded=try VoiceMemory.$probe.withValue(memory) {
                    try VoiceMemory.check(phase,stage:.admission)
                    return try self.referencePCM(source,digest:VoiceTrial.referenceDigest,cancelled:cancelled)
                }
                guard let reference=decoded else { fail(.reference); return }
                // Do not retain a retiring generation to compare model identity.
                let reused = { [weak previous = self.synthesizer] (next:AnyObject) in previous === next }
                let began = self.uptime()
                let opened = try VoiceMemory.$probe.withValue(memory) {
                    try self.model(package:package,narrator:reference,inspecting:{ inspected = $0 },cancelled:cancelled)
                }
                guard let model=opened else { report(.absent); fail(.absent); return }
                let openSeconds = self.uptime() - began
                guard !cancelled() else { fail(.cancelled); return }
                if self.failedGeneration != nil {
                    self.failedGeneration = nil
                    self.unavailable.removeAll()
                }
                self.pressure=nil
                report(.ready)
                var clip = try VoiceMemory.$probe.withValue(memory) {
                    try VoiceTrial.render(model:model,reference:reference,
                                          cancelled:cancelled,stream:stream,watch:watch,progress:progress)
                }
                guard !cancelled() else { clip.remove(); fail(.cancelled); return }
                clip.timing = VoiceTrialTiming(inference:clip.inferenceMilliseconds, samples:clip.sampleCount,
                                               reused:reused(model), modelOpen:openSeconds)
                self.commitTiming(clip.inferenceMilliseconds, owner:token)
                completion(.success(clip))
            } catch VoiceMemory.Issue.pressure {
                self.unload()
                self.pressure = .init(at:process.systemUptime,warning:false)
                report(.pressure)
                fail(.memory)
            } catch LocalMandarin.Issue.cancelled, DialogueModelInstaller.Failure.cancelled, VoiceCacheFailure.cancelled {
                fail(.cancelled)
            } catch DialogueModelInstaller.Failure.noSpace {
                report(.storage)
                fail(.storage)
            } catch is DialogueModelInstaller.Failure {
                if current() { self.failedGeneration = inspected; report(.invalid) }
                fail(.damaged)
            } catch let failure as VoiceTrialFailure {
                fail(failure)
            } catch is VoiceCacheFailure {
                fail(.encoding)
            } catch is LocalMandarin.Issue {
                fail(.invalid)
            } catch {
                if DialogueModelImport.reason(error) == .noSpace { report(.storage); fail(.storage) }
                else { self.unload(); report(.loadFailure); fail(.inference) }
            }
        }
    }

    /// A pending request may claim the first packet, including the brief
    /// interval before the second arrives. Never start in the middle.
    @available(iOS 18.0, macOS 15.0, *)
    private func upcoming(_ cue:SpeechCue, session stamp:VoiceEpoch, join:UUID)
        -> @Sendable ([Float]) -> Void {
        let opening = Mutex(true)
        return { [weak self] samples in
            guard let self, !samples.isEmpty else { return }
            let packet = opening.withLock { first -> (NarrationWait,[Float]?)? in
                defer { first=false }
                return self.locked {
                    guard self.voiceEpoch == stamp, self.enabled, self.rendering?.cue == cue else { return nil }
                    let held = self.pendingHead
                    guard held == nil || held?.join == join else { return nil }
                    self.pendingHead=nil
                    guard let live=self.waiter else {
                        if first, !self.narrationPaused, self.rendering?.ticket == nil,
                           samples.count <= 24_000, let permit=cue.permit, self.wanted.contains(permit) {
                            self.pendingHead=(join,samples)
                        }
                        return nil
                    }
                    guard live.cue == cue, live.stream != nil, self.wanted.contains(live.permit),
                          first || self.rendering?.ticket == nil || self.rendering?.ticket == live.id,
                          (live.suspendedAt ?? self.uptime()) <= live.deadline else { return nil }
                    if (first || held != nil) && !self.narrationPaused {
                        self.waiter?.joined=join
                        self.rendering?.ticket=live.id
                    }
                    return self.waiter?.joined == join ? (live,held?.samples) : nil
                }
            }
            guard let (target,head)=packet, !target.stopped() else { return }
            if let head, !head.isEmpty {
                target.stream?(head)
                guard !target.stopped() else { return }
            }
            target.stream?(samples)
        }
    }

    @available(iOS 18.0, macOS 15.0, *)
    private func generate(_ request: Request, paths: MediaPaths, session stamp: VoiceEpoch,
                          stopped: () -> Bool = { false }) {
        guard let permit = request.cue.permit else { return }
        func cancelled() -> Bool {
            stopped() || !sessionIsCurrent(stamp, permit:permit)
        }
        func report(_ state: Availability) {
            locked { if voiceEpoch == stamp && enabled { publishStateLocked(state) } }
        }
        guard !cancelled() else { return }
        let candidates = request.cue.clips(in:paths)
        let inputs=sources(request.cue,candidates:candidates,paths:paths)
        guard let (take,sourceStamp,confirmedSource)=selectedSource(inputs,digest:permit.sourceSHA256,cancelled:cancelled),
              let result = file(request.key, recording:take) else { return }
        let initial=VoiceCacheFiles.Signature(result)
        let legacy = Self.legacy(result)
        defer {
            if request.cue.requiresSynthesis {
                rememberReplay(permit,current:result,legacy:legacy,source:sourceStamp,owner:stamp.session)
            }
        }
        let legacyStamp = VoiceCacheFiles.Signature(legacy)
        if initial != nil || legacyStamp != nil {
            // Keep existing cache names, including older PCM. A cold read or
            // a changed source stamp needs proof even when size, inode and
            // modification date were all preserved by an in-place edit.
            let confirmed = locked {
                validated[result]?.source == sourceStamp || validated[legacy]?.source == sourceStamp
            }
            guard confirmedSource || confirmed || (try? Self.verify(take,digest:permit.sourceSHA256,stamp:sourceStamp,
                                                  cancelled:cancelled)) == true else { return }
        }
        if let initial {
            if reusable(result,stamp:initial,source:sourceStamp,cancelled:cancelled) { return }
            // An external replacement while the decoder was open is a new
            // candidate. Neither accept it nor overwrite it on this request.
            guard !cancelled(), VoiceCacheFiles.Signature(result)==initial else { return }
        }
        let previous = legacyStamp.flatMap { _ in checkedLegacy(legacy,source:sourceStamp,cancelled:cancelled) }
        guard !cancelled(), !unavailable.contains(request.key),
              legacyStamp == VoiceCacheFiles.Signature(legacy) else { return }
        if let retryLoadAfter, ProcessInfo.processInfo.systemUptime < retryLoadAfter { return }
        let deferStore = retryLiveCacheAfter.map { ProcessInfo.processInfo.systemUptime < $0 } ?? false
        if deferStore {
            // During ENOSPC backoff only serve a live owner. Existing playable
            // files are handled above. Skip speculative, file-only and migration work.
            guard previous == nil, locked({
                guard let active = waiter, active.cue == request.cue else { return false }
                return active.stream != nil && active.validated != nil
            }) else { return }
        }
        if let until=pressure?.until, ProcessInfo.processInfo.systemUptime < until { return }
        let package = archive(in: paths)
        guard embeddedRoot != nil || package != nil || sharedStore != nil else {
            report(bundled.required ? .invalid : .absent)
            return
        }
        if locked({ availability == .invalid }) { return }
        let process = ProcessInfo.processInfo
        guard !process.isLowPowerModeEnabled, process.thermalState != .serious,
              process.thermalState != .critical else { report(.constrained); return }
        var inspected: URL?
        do {
            // Old PCM is already a successful render. Migrate on demand with
            // no model load, and retain it until the verified successor exists.
            if let (stat,samples) = previous {
                let data = try VoiceCacheAAC.encode(samples,cancelled:cancelled)
                guard !cancelled(), result == file(request.key,recording:take),
                      sourceStamp == VoiceCacheFiles.Signature(reference:take),
                      initial == VoiceCacheFiles.Signature(result),
                      stat == VoiceCacheFiles.Signature(legacy) else { return }
                do {
                    try commit(data,to:result,source:sourceStamp,replacing:(legacy,stat),cancelled:cancelled)
                } catch DialogueModelInstaller.Failure.noSpace {
                    // A failed migration still has its validated PCM source.
                    guard !cancelled() else { return }
                    retryLiveCacheAfter = ProcessInfo.processInfo.systemUptime + 30
                }
                return
            }
            let diagnostic=VoiceMemory.Probe()
            guard locked({
                guard enabled,voiceEpoch == stamp,wanted.contains(permit) else { return false }
                activeGenerationProbe=diagnostic
                return true
            }) else { return }
            defer {
                diagnostic.close()
                let reading=diagnostic.reading
                locked {
                    if activeGenerationProbe === diagnostic { activeGenerationProbe=nil }
                    guard let reading,enabled,voiceEpoch == stamp,wanted.contains(permit) else { return }
                    metrics?.recordMemory(reading,forSession:boundMetricSession)
                }
            }
            let phase=admission
            if locked({ waiter?.cue == request.cue }) { trimForAdmission(phase) }
            try VoiceMemory.$probe.withValue(diagnostic) {
                try VoiceMemory.check(phase,stage:.admission)
            }
            // A missing, protected or corrupt reference affects this take only.
            // Retry when it becomes readable. Never cool down the shared engine.
            let roleKey = request.roleVoiceKey
            var pcm: [Float]?
            if let roleKey, let live = synthesizer as? LocalMandarin, live.hasRoleVoice(roleKey) {
                // Language and caption can change, but the verified source
                // must still match before the worker reuses the speaker.
                guard confirmedSource || (try? Self.verify(take,digest:permit.sourceSHA256,stamp:sourceStamp,
                                        cancelled:cancelled)) == true else { return }
            } else {
                pcm = try VoiceMemory.$probe.withValue(diagnostic) {
                    try referencePCM(take,digest:permit.sourceSHA256,expected:sourceStamp,
                                     verified:confirmedSource,cancelled:cancelled)
                }
                guard pcm != nil else { return }
            }
            guard !cancelled(), result == file(request.key, recording:take) else { return }
            let starting = synthesizer == nil
            if starting { report(.checking) }
            // A jump may end a cold task without reconfiguring the whole
            // workshop. Never leave it stuck at "checking", nor overwrite a
            // newer settings session or memory-pressure notification.
            defer {
                if starting {
                    locked {
                        if session == stamp.session, enabled, availability == .checking {
                            availability = synthesizer == nil ? .detected : .ready
                        }
                    }
                }
            }
            var handoff: (id:UUID, needsModel:Bool)?
            func stopLoad() -> Bool {
                guard cancelled() else { return false }
                // Only a verified immutable graph can be needed by the next
                // owner. Never move its prompt, speaker, samples or cache key.
                guard !stopped(), bundled.required, !embeddedRejected, let root = embeddedRoot,
                      installedRoot == root, root == verifiedEmbedded,
                      let owner = locked({ () -> NarrationWait? in
                          guard enabled, voiceEpoch == stamp, loadingCue == request.cue,
                                wanted.contains(permit),
                                let live = waiter, !live.attempted, live.permit != permit,
                                live.permit.project == permit.project, wanted.contains(live.permit),
                                (live.suspendedAt ?? uptime()) <= live.deadline else { return nil }
                          return live
                      }), !owner.stopped() else { return true }
                if handoff?.id != owner.id {
                    // Prioritize an existing take, including a cold disk cache
                    // which the mixer cannot trust until it has been checked.
                    guard let next = Request(owner.cue) else { return true }
                    let records = sources(owner.cue,candidates:owner.cue.clips(in:paths),paths:paths)
                    let needsModel = !records.isEmpty && records.allSatisfy { url in
                        guard let result = file(next.key,recording:url) else { return false }
                        return VoiceCacheFiles.Signature(result) == nil &&
                               VoiceCacheFiles.Signature(Self.legacy(result)) == nil
                    }
                    handoff = (owner.id,needsModel)
                }
                return handoff?.needsModel != true
            }
            let narrator = request.cue.narrationReference == EmbeddedSpeech.key ? pcm:nil
            let opened = try VoiceMemory.$probe.withValue(diagnostic) {
                try model(package:package,narrator:narrator,inspecting:{ inspected = $0 },cancelled:stopLoad)
            }
            guard let model=opened else { report(.absent); return }
            guard !cancelled() else { return }
            // A newly installed shared generation can replace the resident
            // model during discovery. A vector cannot cross that boundary.
            if pcm == nil, let roleKey, !model.hasRoleVoice(roleKey) {
                pcm = try VoiceMemory.$probe.withValue(diagnostic) {
                    try referencePCM(take,digest:permit.sourceSHA256,expected:sourceStamp,
                                     verified:confirmedSource,cancelled:cancelled)
                }
                guard pcm != nil, !cancelled() else { return }
            }
            report(.ready)
            let seed = UInt64(request.key.prefix(16), radix: 16) ?? 314
            // An existing listener stays bound to its original ticket.
            // Speculative work may admit a listener only at its first packet.
            let listener = locked { () -> NarrationWait? in
                guard voiceEpoch == stamp, enabled, wanted.contains(permit) else { return nil }
                rendering = (request.cue,nil)
                guard let active = waiter, active.cue == request.cue else { return nil }
                rendering?.ticket = active.id
                waiter?.direct = active.stream != nil
                return active
            }
            listener?.progress(true)
            defer {
                // Wake the mixer through the ordinary completion path even
                // when the renderer emitted nothing or the cache write failed.
                // Only the ticket that owned this attempt skips a second run.
                let superseded = stopped()
                locked {
                    if !superseded, voiceEpoch == stamp, let id = rendering?.ticket,
                       waiter?.id == id, waiter?.cue == request.cue {
                        waiter?.attempted = true
                    }
                    rendering = nil
                }
            }
            // All requests here have already passed the permit, language and
            // reference checks. A same-line dub can join at packet zero too.
            let join = listener == nil ? UUID() : nil
            let audio = try VoiceMemory.$probe.withValue(diagnostic) {
                try model.render(reference:pcm, text:permit.input, seed:seed,
                                 narratorKey:request.cue.narrationReference,
                                 roleWithoutTake:request.cue.roleReference != nil,
                                 roleVoiceKey:roleKey,
                                 language:request.language,stream:listener?.stream ?? join.map {
                                     upcoming(request.cue,session:stamp,join:$0)
                                 },cancelled:{
                                     guard cancelled() else { return false }
                                     // Wind-down may overlap a replay of the same cue.
                                     self.locked { self.rendering = nil }
                                     return true
                                 })
            }
            guard !cancelled() else { return }
            // The full render has passed all stop, reference and waveform
            // checks. Disk space cannot turn a healthy live line into a retry.
            let recipient = listener ?? locked { () -> NarrationWait? in
                // A single-packet prediction can finish without a second
                // callback. Never admit a listener after picking the recipient.
                pendingHead=nil
                guard let join, waiter?.joined == join else { return nil }
                return waiter
            }
            var liveAccepted = false
            if let listener = recipient, !listener.stopped(), locked({ waiter?.id == listener.id }) {
                listener.validated?()
                liveAccepted = listener.stream != nil && listener.validated != nil
            }
            if deferStore {
                guard liveAccepted else { return }
            } else {
                do {
                    let encoded = try VoiceCacheAAC.encode(audio.pcm,cancelled:cancelled)
                    guard !cancelled(), result == file(request.key,recording:take),
                          sourceStamp == VoiceCacheFiles.Signature(reference:take),
                          legacyStamp == VoiceCacheFiles.Signature(legacy),
                          initial == VoiceCacheFiles.Signature(result) else { return }
                    try commit(encoded,to:result,source:sourceStamp,cancelled:cancelled)
                } catch DialogueModelInstaller.Failure.noSpace {
                    // The model succeeded. A missing required file is a failure
                    // for this listener, but must not block the next live line.
                    guard !cancelled() else { return }
                    retryLiveCacheAfter = ProcessInfo.processInfo.systemUptime + 30
                    guard liveAccepted else {
                        if recipient != nil { report(.storage) }
                        return
                    }
                }
            }
            guard !cancelled() else { return }
            commitTiming(audio.milliseconds, owner:stamp, permit:permit)
        } catch DialogueModelInstaller.Failure.cancelled, VoiceCacheFailure.cancelled {
            return
        } catch is VoiceCacheFailure {
            // Keep the healthy model and the original-language alternative.
            // A codec failure on one take must not disable all other lines.
            report(.loadFailure)
        } catch VoiceMemory.Issue.pressure {
            unload()
            pressure = .init(at:ProcessInfo.processInfo.systemUptime,warning:false)
            report(.pressure)
        } catch LocalMandarin.Issue.cancelled {
            return
        } catch DialogueModelInstaller.Failure.noSpace {
            retryLoadAfter = ProcessInfo.processInfo.systemUptime + 30
            report(.storage)
        } catch is DialogueModelInstaller.Failure {
            guard !cancelled() else { return }
            unavailable.insert(request.key)
            failedGeneration = inspected
            report(.invalid)
        } catch LocalMandarin.Issue.rejected {
            unavailable.insert(request.key)
        } catch LocalMandarin.Issue.format, LocalMandarin.Issue.invalid {
            // A bad individual recording must not disable other voice lines.
            unavailable.insert(request.key)
        } catch {
            // File protection, Core ML compilation or resource contention can
            // be transient. Keep the verified installation and retry later.
            unload()
            retryLoadAfter = ProcessInfo.processInfo.systemUptime + 30
            report(.loadFailure)
        }
    }

    private func applyPlaybackHits(duringCommit:Bool = false, keeping legacy:URL? = nil) -> URL? {
        let batch = locked {
            // A pending legacy hit still owns its path until this migration
            // yields to the playback queue's scheduled acknowledgement.
            let batch = pendingHits
            pendingHits = [:]
            if let legacy, let hit = batch[legacy] { pendingHits[legacy] = hit }
            return batch
        }
        var latest:URL?
        for (clip,hit) in batch.sorted(by:{ $0.value.rank < $1.value.rank }) {
            guard clip != legacy, !indexed || counted[clip] != nil,
                  locked({ session == hit.owner && validated[clip] == hit.entry }),
                  !duringCommit || VoiceCacheFiles.Signature(clip) == hit.entry.output else { continue }
            remember(clip,size:hit.entry.output.size)
            latest = clip
        }
        return latest
    }

    private func remember(_ url: URL, size: Int) {
        guard indexed else {
            if earlyHits.count >= SpeechOptions.historyLimit, earlyHits[url] == nil,
               let oldest = earlyHits.min(by: { $0.value < $1.value })?.key {
                earlyHits[oldest] = nil
            }
            hitSerial &+= 1
            earlyHits[url] = hitSerial
            return
        }
        if let old = counted[url] { byteCount -= old }
        byteCount += size
        counted[url] = size
        guard recent.last != url else { return }
        if let index = recent.firstIndex(of:url) { recent.remove(at:index) }
        recent.append(url)
    }

    // Keep the verified version even if playback validation is later dropped.
    private typealias MigrationSource = (url:URL, stamp:VoiceCacheFiles.Signature)

    /// An entry may have been moved or replaced since the LRU was built.
    /// A stale cache key never grants permission to remove a directory.
    private func discardRender(_ url:URL, retiring:MigrationSource? = nil) throws {
        guard VoiceCacheFiles.ownedAudio(url.lastPathComponent),
              url.deletingLastPathComponent().standardizedFileURL.path == rendered.standardizedFileURL.path
        else { throw VoiceCacheFailure.invalid }
        let manager = FileManager.default
        guard manager.fileExists(atPath:url.path) else { return }
        let attributes = try manager.attributesOfItem(atPath:url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular else { return }
        try verifyMigration(retiring)
        try VoiceCacheFiles.removeRender(url)
    }

    // A move or rewrite during migration revokes the old validation. Count
    // any replacement on disk without giving it the old take's recency.
    private func verifyMigration(_ source:MigrationSource?) throws {
        guard let source, VoiceCacheFiles.Signature(source.url) != source.stamp else { return }
        let legacy = source.url
        forget(legacy)
        if let info = try? FileManager.default.attributesOfItem(atPath:legacy.path),
           info[.type] as? FileAttributeType == .typeRegular,
           let size = (info[.size] as? NSNumber)?.intValue {
            counted[legacy] = size
            byteCount += size
            recent.insert(legacy,at:0)
        }
        throw VoiceCacheFailure.cancelled
    }

    private func reserveEviction(_ url:URL) -> Bool {
        locked {
            guard pendingHits[url] == nil, VoiceRenderUse.beginWrite(url) else { return false }
            evicting = url
            return true
        }
    }

    private func releaseEviction(_ url:URL) {
        locked { evicting = nil }
        VoiceRenderUse.endWrite(url)
    }

    private func forget(_ url:URL, pruning:Bool = true) {
        byteCount -= counted.removeValue(forKey:url) ?? 0
        locked {
            validated[url]=nil
            removeReplayHintLocked(url)
        }
        if pruning { recent.removeAll { $0 == url } }
    }

    // Losing the cache folder invalidates its inventory. Keep an already
    // verified line playing and allow the next preload to rebuild the index.
    private func renderIO<T>(_ body:() throws -> T) throws -> T {
        do { return try body() }
        catch {
            if DialogueModelImport.reason(error) == .noSpace { throw DialogueModelInstaller.Failure.noSpace }
            let cause = error as NSError
            guard (cause.domain == NSCocoaErrorDomain &&
                   (cause.code == CocoaError.fileNoSuchFile.rawValue || cause.code == CocoaError.fileReadNoSuchFile.rawValue)) ||
                  (cause.domain == NSPOSIXErrorDomain && cause.code == Int(POSIXErrorCode.ENOENT.rawValue)) else {
                throw VoiceCacheFailure.encoding
            }
            resetRenderIndex()
            throw VoiceCacheFailure.cancelled
        }
    }

    private func indexRenders(cancelled:()->Bool) throws {
        let files = FileManager.default
        if !indexed {
            let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey, .contentAccessDateKey, .isRegularFileKey, .isSymbolicLinkKey]
            // A directory entry may be added, removed, or renamed during
            // enumeration. Do not publish a stale inventory or reserve space
            // against it. The next write retries with a fresh snapshot.
            func revision() throws -> (Date, UInt64) {
                let entry = try renderIO { try files.attributesOfItem(atPath:rendered.path) }
                guard entry[.type] as? FileAttributeType == .typeDirectory,
                      let date = entry[.modificationDate] as? Date else { throw VoiceCacheFailure.cancelled }
                return (date,(entry[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0)
            }
            let before = try revision()
            let list = try renderIO { try files.contentsOfDirectory(atPath:rendered.path) }
            // Replacements never inherit a prior file's position. Check just
            // the recorded hits on this worker, never on the playback queue.
            var order = [URL:UInt64]()
            for (item,rank) in earlyHits {
                guard !cancelled() else { throw VoiceCacheFailure.cancelled }
                if let seen = locked({ validated[item]?.output }), VoiceCacheFiles.Signature(item) == seen {
                    order[item] = rank
                }
            }
            let rows: [(URL, Int, Date, UInt64)] = try list.compactMap { name in
                guard !cancelled() else { throw VoiceCacheFailure.cancelled }
                guard VoiceCacheFiles.ownedAudio(name) else { return nil }
                let item = rendered.appendingPathComponent(name,isDirectory:false)
                guard let stat = try? item.resourceValues(forKeys: keys), stat.isRegularFile == true, stat.isSymbolicLink != true,
                      let size = stat.fileSize else { return nil }
                let date = max(stat.contentAccessDate ?? .distantPast, stat.contentModificationDate ?? .distantPast)
                return (item, size, date, order[item] ?? 0)
            }
            var sizes = [URL:Int]()
            var rank = [URL]()
            var total = 0
            for row in rows.sorted(by: { $0.3 == $1.3 ? $0.2 < $1.2 : $0.3 < $1.3 }) {
                sizes[row.0] = row.1
                rank.append(row.0)
                total += row.1
            }
            guard !cancelled(), try revision() == before else { throw VoiceCacheFailure.cancelled }
            counted = sizes
            recent = rank
            byteCount = total
            indexed = true
            earlyHits.removeAll()
            hitSerial = 0
        }
    }

    private func diskLimit(warning: Bool = false) -> Int {
        let system = ProcessInfo.processInfo
        let now = system.systemUptime
        let pressed = warning || (pressure?.until ?? 0) > now
        if pressed {
            renderBudget = min(capacity,RenderFileBudget.minimum)
            nextBudgetCheck = max(nextBudgetCheck,now + 20)
        } else if now >= nextBudgetCheck {
            renderBudget = Self.availableBudget(root:root,capacity:capacity)
            nextBudgetCheck = now + 20
        }
        budgetLock.withLock { measuredLimit = renderBudget }
        return renderBudget
    }

    private static func availableBudget(root:URL,capacity:Int) -> Int {
        let system = ProcessInfo.processInfo
        let volume = try? FileManager.default.attributesOfFileSystem(forPath:root.deletingLastPathComponent().path)
        let free = (volume?[.systemFreeSize] as? NSNumber)?.int64Value
        let heat = system.thermalState
        return min(capacity,RenderFileBudget.limit(freeDisk:free,freeMemory:VoiceMemory.available,
            constrained:heat == .serious || heat == .critical,
            lowPower:system.isLowPowerModeEnabled || heat == .fair,pressure:false))
    }

    /// Coalesce timer requests. Yield between small batches when upgrading a
    /// large old cache. Never spin on protected files or a paused player.
    private func scheduleRenderSweep(after delay:TimeInterval) {
        let due = ProcessInfo.processInfo.systemUptime + delay
        if let earlier = maintenanceDue, earlier <= due { return }
        maintenanceDue = due
        queue.asyncAfter(deadline:.now()+delay) { [weak self] in
            guard let self, self.maintenanceDue == due else { return }
            self.maintenanceDue = nil
            self.sweepRenders()
        }
    }

    private func sweepRenders() {
        guard SharedModelStore.isDirectory(root), SharedModelStore.isDirectory(rendered) else {
            if indexed { resetRenderIndex() }
            return
        }
        func busy() -> Bool { locked { waiter != nil } }
        do {
            guard !busy() else { scheduleRenderSweep(after:3); return }
            try indexRenders(cancelled:busy)
            let limit = diskLimit()
            let before = counted.count
            if try !trimRenders(to:limit,cancelled:busy) {
                scheduleRenderSweep(after:counted.count < before ? 0.25 : 30)
            } else if byteCount > RenderFileBudget.minimum {
                scheduleRenderSweep(after:30)
            }
        } catch {
            // A waiter cannot wait behind maintenance. Retry protected files
            // and stale directory snapshots later, never on the main thread.
            scheduleRenderSweep(after:busy() ? 3 : 30)
        }
    }

    private func trimRenders(to limit:Int, incoming:Int = 0, growth:Int = 0,
                             target:URL? = nil, legacy:URL? = nil, cancelled:()->Bool) throws -> Bool {
        func fits() -> Bool {
            counted.count + incoming <= SpeechOptions.historyLimit && byteCount + growth <= limit
        }
        guard !fits() else { return true }
        _ = applyPlaybackHits(duringCommit:true,keeping:legacy)
        var removed = 0
        defer {
            if removed > 0 { recent.removeAll { counted[$0] == nil } }
        }
        for oldest in recent where oldest != target && oldest != legacy {
            guard !cancelled() else { throw VoiceCacheFailure.cancelled }
            guard reserveEviction(oldest) else { continue }
            defer { releaseEviction(oldest) }
            try discardRender(oldest)
            forget(oldest,pruning:false)
            removed += 1
            if fits() { return true }
            if removed == 32 { break }
        }
        return false
    }

    /// Never evict a legacy source before its replacement succeeds.
    private func commit(_ data: Data, to url: URL, source:VoiceCacheFiles.Signature, replacing previous:MigrationSource? = nil,
                        cancelled:()->Bool = { false }) throws {
        let legacy = previous?.url
        let files = FileManager.default
        guard !cancelled() else { throw VoiceCacheFailure.cancelled }
        guard VoiceCacheFiles.ownedAudio(url.lastPathComponent) else { throw VoiceCacheFailure.invalid }
        do {
            try files.createDirectory(at:root.deletingLastPathComponent(),withIntermediateDirectories:true)
            try SharedModelStore.ensureDirectory(root)
            if !SharedModelStore.isDirectory(rendered) {
                try SharedModelStore.ensureDirectory(rendered)
                resetRenderIndex()
            }
        } catch {
            if DialogueModelImport.reason(error) == .noSpace { throw DialogueModelInstaller.Failure.noSpace }
            throw VoiceCacheFailure.encoding
        }
        try indexRenders(cancelled:cancelled)
        let limit = diskLimit()
        try verifyMigration(previous)
        guard data.count <= limit else { throw DialogueModelInstaller.Failure.noSpace }
        guard VoiceRenderUse.beginWrite(url) else { throw VoiceCacheFailure.cancelled }
        defer { VoiceRenderUse.endWrite(url) }
        // A legacy migration is not guaranteed to retire its source. Only
        // pre-credit the file replaced by this atomic write.
        let replacing = counted[url] ?? 0
        // Reserve the slot before publishing. Even when an old WAV cannot
        // be retired, disk usage never goes above the item limit.
        let incoming = counted[url] == nil ? 1 : 0
        guard try trimRenders(to:limit,incoming:incoming,growth:data.count - replacing,
                              target:url,legacy:legacy,cancelled:cancelled) else {
            scheduleRenderSweep(after:0.25)
            throw VoiceCacheFailure.cancelled
        }
        guard !cancelled() else { throw VoiceCacheFailure.cancelled }
        try verifyMigration(previous)
        try renderIO { try data.write(to:url,options:.atomic) }
        remember(url, size: data.count)
        if byteCount > RenderFileBudget.minimum { scheduleRenderSweep(after:30) }
        if url.pathExtension == "m4a" {
            let stamp = VoiceCacheFiles.Signature(url)
            locked { validated[url] = stamp.map { ValidatedTake(output:$0,source:source) } }
        }
        if let legacy, reserveEviction(legacy) {
            defer { releaseEviction(legacy) }
            if (try? discardRender(legacy,retiring:previous)) != nil { forget(legacy) }
        }
    }

    #if VOICE_DIAGNOSTICS && os(macOS)
    func checkStorage(for cue: SpeechCue, wave: Data, source: URL) throws {
        guard let request = Request(cue), let url = file(request.key,recording:source),
              let original = VoiceCacheFiles.Signature(reference:source) else {
            throw DialogueModelInstaller.Failure.invalid
        }
        try queue.sync {
            let target=Self.legacy(url)
            try commit(wave,to:target,source:original)
            guard checkedLegacy(target,source:original,cancelled:{false}) != nil else { throw VoiceCacheFailure.invalid }
        }
    }

    func finishQueuedWork() { predictions.wait(); queue.sync {} }
    #endif
}
