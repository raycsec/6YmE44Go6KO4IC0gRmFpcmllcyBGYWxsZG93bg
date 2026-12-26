import Foundation
import CryptoKit
#if os(iOS)
import os
#endif

/// The mixer only looks up completed files. Token generation, model loading,
/// hashing, resampling and eviction are all confined to this utility queue.
final class SpeechWorkshop: @unchecked Sendable {
    enum Availability: Equatable {
        case off, unsupported, absent, detected, checking, ready, constrained, invalid, storage, pressure, loadFailure
    }

    struct Request: Sendable {
        let cue: SpeechCue
        let key: String

        init?(_ cue: SpeechCue) {
            guard cue.language == .zh, let permit = cue.permit else { return nil }
            self.cue = cue
            let values = ["zh-r1", DialogueWeights.fingerprint, permit.project, cue.id, cue.actor,
                          cue.take, cue.text, permit.input, permit.sourceSHA256]
            var h = SHA256()
            for value in values {
                let bytes = Data(value.utf8)
                h.update(data: Data(String(bytes.count).utf8))
                h.update(data: Data([0]))
                h.update(data: bytes)
            }
            key = h.finalize().map { String(format:"%02x", $0) }.joined()
        }
    }

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "reader.local.dialogue", qos: .utility, autoreleaseFrequency: .workItem)
    private let predictions = DispatchGroup()
    private weak var metrics: VoiceWindow?
    private let root: URL
    private let capacity: Int
    private let lookupSharedStore: @Sendable () -> SharedModelStore?

    // Protected by lock. Nothing holding the lock calls the model or the disk.
    private var availability = Availability.off
    private var enabled = false
    private var canDiscoverShared = false
    private var limit = 2
    private var ticket: UInt64 = 0
    private var session: UInt64 = 0
    private var wanted: Set<SpeechPermit> = []

    // Queue-confined, including ownership of all MLModel / AVAudioFile instances.
    private var synthesizer: AnyObject?
    private var installedRoot: URL?
    private var sharedStore: SharedModelStore?
    private var failedGeneration: URL?
    private var unavailable: Set<String> = []
    private var counted: [URL: Int] = [:]
    private var recent: [URL] = []
    private var byteCount = 0
    private var indexed = false
    private var idle: DispatchWorkItem?
    private var idleRevision: UInt64 = 0
    private var lastWarning: TimeInterval?
    private var retryLoadAfter: TimeInterval?

    init(metrics: VoiceWindow, root: URL? = nil, capacity: Int = 96 << 20,
         sharedStore: (@Sendable () -> SharedModelStore?)? = nil) {
        self.metrics = metrics
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        let directory = root ?? caches ?? FileManager.default.temporaryDirectory
        self.root = directory.appendingPathComponent("OfflineDialogue", isDirectory: true)
        self.lookupSharedStore = sharedStore ?? { root == nil ? SharedModelStore.playbackStore() : nil }
        self.capacity = capacity
    }

    private func locked<T>(_ f: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return f()
    }

    var state: Availability { locked { availability } }
    var lookahead: Int { locked { enabled ? limit : 0 } }
    private var rendered: URL { root.appendingPathComponent("Spoken", isDirectory: true) }
    private var models: URL { root.appendingPathComponent("Weights", isDirectory: true) }
    private func file(_ key: String, recording: URL) -> URL? {
        // Keep the mixer path metadata-only. Replacing an original in Files
        // invalidates its cache without hashing audio on the control queue.
        guard let stat = try? FileManager.default.attributesOfItem(atPath:recording.path),
              let size = stat[.size] as? NSNumber,
              let changed = stat[.modificationDate] as? Date,
              let inode = stat[.systemFileNumber] as? NSNumber else { return nil }
        // Invalidate audio after a processing change without reseeding the model.
        let version = [DialogueProsody.revision, key, String(size.uint64Value), String(inode.uint64Value),
                       String(changed.timeIntervalSince1970.bitPattern)].joined(separator: "|")
        let versioned = SHA256.hash(data: Data(version.utf8)).map { String(format: "%02x", $0) }.joined()
        return rendered.appendingPathComponent(versioned + ".wav")
    }

    func configure(options: SpeechOptions, paths: MediaPaths) {
        let status: Availability
        if !options.enabled { status = .off }
        else if #available(iOS 18.0, macOS 15.0, *) { status = .checking }
        else { status = .unsupported }
        let stamp = locked { () -> UInt64 in
            session &+= 1
            ticket &+= 1
            wanted.removeAll()
            enabled = status == .checking
            canDiscoverShared = false
            availability = status
            limit = options.lookahead
            return session
        }
        queue.async { [weak self] in
            guard let self, self.locked({ self.session == stamp }) else { return }
            self.unavailable.removeAll()
            self.failedGeneration = nil
            self.retryLoadAfter = nil
            guard status == .checking else {
                self.unload()
                self.metrics?.clearInference()
                return
            }
            self.sharedStore = self.lookupSharedStore()
            let published = self.sharedStore?.published()
            let available = published != nil || self.archive(in: paths) != nil
            let local = DialogueModelInstaller.installed(in: self.models)
            if let active = self.installedRoot, active != published, published != nil || active != local {
                self.unload()
                self.installedRoot = nil
            }
            if !available {
                self.unload()
                self.installedRoot = nil
                self.metrics?.clearInference()
                // Only the unshared legacy cache is owned by this app. Never
                // delete a group revision when a member removes its own archive.
                if self.sharedStore == nil {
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
                    self.availability = available ? .detected : .absent
                }
            }
        }
    }

    private func archive(in paths: MediaPaths) -> URL? {
        let key = DialogueWeights.archiveName
        return paths.asset("Models/" + key, roots: [paths.documents]) ?? paths.asset(key, roots: [paths.documents])
    }

    /// A pre-recorded Chinese take always wins. For narration the sole source
    /// is its explicitly named, digest-bound reference, never a role or SFX.
    private func source(_ cue: SpeechCue, candidates: [MediaPaths.VoiceClip], paths: MediaPaths?) -> URL? {
        guard !candidates.contains(where: { $0.language == .zh }) else { return nil }
        if cue.isNarration {
            guard let key = cue.narrationReference else { return nil }
            return paths?.asset("Voice/zh/" + key + ".m4a")
        }
        return candidates.first(where: { $0.language == .ja })?.url
    }

    /// The control queue never waits for synthesis. Only play a cached result if
    /// this exact line still opts in and no imported/bundled recording supersedes it.
    func cached(_ cue: SpeechCue?, candidates: [MediaPaths.VoiceClip], paths: MediaPaths? = nil) -> URL? {
        guard let cue, cue.language == .zh, cue.permit != nil,
              locked({ enabled && availability != .absent && availability != .invalid }),
              let take = source(cue,candidates:candidates,paths:paths),
              let request = Request(cue), let url = file(request.key, recording:take) else { return nil }
        guard let stat = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              stat.isRegularFile == true, let bytes = stat.fileSize, (44...1_200_044).contains(bytes) else { return nil }
        queue.async { [weak self] in self?.remember(url, size: bytes) }
        return url
    }

    /// The first page or a direct jump may not have been prefetched. Only a
    /// narrator has no source-language fallback. The voice ticket is cancelled
    /// by a turn, leaving no late playback on the next page.
    func resolveNarration(_ cue: SpeechCue, paths: MediaPaths,
                          stopped: @escaping @Sendable () -> Bool,
                          completion: @escaping @Sendable () -> Void) {
        guard cue.isNarration, let permit = cue.permit, let request = Request(cue),
              let stamp = locked({ () -> UInt64? in
                  guard enabled, availability != .invalid, availability != .absent else { return nil }
                  wanted.insert(permit)
                  return session
              }) else { completion(); return }
        let deadline = ProcessInfo.processInfo.systemUptime + 30
        queue.async { [weak self] in
            defer { completion() }
            guard let self, !stopped(), self.sessionIsCurrent(stamp, permit:permit) else { return }
            if let at = self.lastWarning, ProcessInfo.processInfo.systemUptime - at < 90 { return }
            if #available(iOS 18.0, macOS 15.0, *) {
                self.generate(request, paths:paths, session:stamp) {
                    stopped() || ProcessInfo.processInfo.systemUptime > deadline
                }
            }
        }
    }

    private func sessionIsCurrent(_ stamp: UInt64, permit: SpeechPermit) -> Bool {
        locked { enabled && session == stamp && wanted.contains(permit) }
    }

    func cancel(purge: Bool, memoryWarning: Bool = false) {
        locked {
            ticket &+= 1
            wanted.removeAll()
            if memoryWarning && enabled { availability = .pressure }
        }
        if purge {
            queue.async { [weak self] in
                self?.unload()
                if memoryWarning { self?.lastWarning = ProcessInfo.processInfo.systemUptime }
            }
        }
    }

    /// Advancing by one page should not kill the previous page's first prediction.
    /// Keep an in-flight result only if the corresponding line is still wanted.
    func schedule(_ future: [SpeechCue], current: SpeechCue?, paths: MediaPaths) {
        let depth = lookahead
        guard depth > 0 else { return }
        let requested = future.filter { $0.permit != nil }
        var work = Array(requested.prefix(depth))
        if let current, current.permit != nil {
            if current.isNarration {
                work.removeAll { $0 == current }
                work.insert(current, at:0)
            } else if !work.contains(current) {
                work.append(current)
            }
        }
        let rev = locked { () -> (UInt64, UInt64) in
            ticket &+= 1
            wanted = Set(work.compactMap(\.permit))
            return (session, ticket)
        }
        guard locked({ canDiscoverShared || (availability != .absent && availability != .invalid) }) else { return }
        enqueue(work[...], revision: rev, paths:paths)
    }

    /// Yield between lines. A pending request for the *current* narration can
    /// now use the first completed WAV before any speculative lines start.
    private func enqueue(_ plan: ArraySlice<SpeechCue>, revision rev:(UInt64,UInt64), paths:MediaPaths) {
        guard let cue = plan.first else { return }
        queue.async(group:predictions) { [weak self] in
            guard let self, self.locked({ self.ticket == rev.1 && self.session == rev.0 && self.enabled }) else { return }
            // Another app may finish installing while this title stays open.
            if self.state == .absent || self.state == .invalid {
                guard let published = self.sharedStore?.published(), published != self.failedGeneration else { return }
                self.unload()
                self.installedRoot = nil
                self.failedGeneration = nil
                self.unavailable.removeAll()
                self.locked { if self.session == rev.0 { self.availability = .detected } }
            }
            if let at = self.lastWarning, ProcessInfo.processInfo.systemUptime - at < 90 {
                self.locked { if self.session == rev.0 { self.availability = .pressure } }
                return
            }
            if #available(iOS 18.0, macOS 15.0, *) {
                if let request = Request(cue) {
                    autoreleasepool { self.generate(request, paths: paths, session: rev.0) }
                }
                guard self.locked({ self.ticket == rev.1 && self.session == rev.0 }) else { return }
                self.enqueue(plan.dropFirst(), revision:rev, paths:paths)
            }
        }
    }

    private func unload() {
        idle?.cancel()
        idle = nil
        idleRevision &+= 1
        synthesizer = nil
    }

    private func armUnload() {
        idle?.cancel()
        idleRevision &+= 1
        let revision = idleRevision
        let work = DispatchWorkItem { [weak self] in
            if let self, self.idleRevision == revision { self.unload() }
        }
        idle = work
        queue.asyncAfter(deadline: .now() + 60, execute: work)
    }

    /// Bound memory even for a long lossless reference. Keep no compressed
    /// audio buffers alive while the speech model is opening.
    private static func verify(_ url:URL, digest:String, cancelled:() -> Bool) throws -> Bool {
        guard let size = try url.resourceValues(forKeys:[.fileSizeKey]).fileSize,
              (1...8_388_608).contains(size) else { return false }
        let file = try FileHandle(forReadingFrom:url)
        defer { try? file.close() }
        var hash = SHA256()
        var left = size
        while left > 0 {
            guard !cancelled(), let chunk = try file.read(upToCount:min(left,131_072)),
                  !chunk.isEmpty else { return false }
            hash.update(data:chunk)
            left -= chunk.count
        }
        guard (try file.read(upToCount:1))?.isEmpty != false else { return false }
        return hash.finalize().map { String(format:"%02x",$0) }.joined() == digest
    }

    @available(iOS 18.0, macOS 15.0, *)
    private func generate(_ request: Request, paths: MediaPaths, session stamp: UInt64,
                          stopped: () -> Bool = { false }) {
        guard let permit = request.cue.permit, !unavailable.contains(request.key) else { return }
        func cancelled() -> Bool {
            stopped() || !sessionIsCurrent(stamp, permit:permit)
        }
        func report(_ state: Availability) {
            locked { if session == stamp && enabled { availability = state } }
        }
        guard !cancelled() else { return }
        if let retryLoadAfter, ProcessInfo.processInfo.systemUptime < retryLoadAfter { return }
        if let at = lastWarning, ProcessInfo.processInfo.systemUptime - at < 90 { return }
        let candidates = paths.clips(permit.take, preferred: .zh)
        guard let take = source(request.cue, candidates:candidates, paths:paths),
              let result = file(request.key, recording:take) else { return }
        if let n = try? result.resourceValues(forKeys: [.fileSizeKey]).fileSize, n > 44 {
            remember(result, size: n)
            return
        }
        let package = archive(in: paths)
        guard package != nil || sharedStore != nil else { report(.absent); return }
        if locked({ availability == .invalid || availability == .storage }) { return }
        let process = ProcessInfo.processInfo
        guard !process.isLowPowerModeEnabled, process.thermalState != .serious,
              process.thermalState != .critical else { report(.constrained); return }
        do {
            try VoiceMemory.check(synthesizer == nil ? .cold : .running)
            // A missing, protected or corrupt reference affects this take only.
            // Retry when it becomes readable. Never cool down the shared engine.
            guard (try? Self.verify(take,digest:permit.sourceSHA256,cancelled:cancelled)) == true,
                  !cancelled(), let pcm = try? LocalMandarin.mono24k(take) else { return }
            guard !cancelled(), result == file(request.key, recording:take) else { return }
            let model: LocalMandarin
            if let ready = synthesizer as? LocalMandarin {
                model = ready
            } else {
                report(.checking)
                let base: URL
                // Only a private path can be trusted across cold loads. A
                // sibling may have published a repair while the model was idle.
                if let cached = installedRoot, package != nil, sharedStore == nil,
                   cached == DialogueModelInstaller.installed(in: models), SharedModelStore.isDirectory(cached) {
                    base = cached
                } else {
                    guard let installed = try DialogueModelInstaller.prepare(archive: package, local: models,
                                                                            shared: sharedStore, cancelled: cancelled) else {
                        report(.absent)
                        return
                    }
                    base = installed
                    installedRoot = base
                }
                guard !cancelled() else { return }
                model = try LocalMandarin(root: base)
                synthesizer = model
                retryLoadAfter = nil
                armUnload()
            }
            guard !cancelled() else { return }
            report(.ready)
            let seed = UInt64(request.key.prefix(16), radix: 16) ?? 314
            let audio = try model.render(reference:pcm, text:permit.input, seed:seed,
                                         narratorKey:request.cue.narrationReference, cancelled:cancelled)
            guard !cancelled() else { return }
            try commit(audio.wave, to: result)
            guard !cancelled() else { return }
            metrics?.recordInference(milliseconds: audio.milliseconds)
            armUnload()
        } catch DialogueModelInstaller.Failure.cancelled {
            return
        } catch VoiceMemory.Issue.pressure {
            unload()
            lastWarning = ProcessInfo.processInfo.systemUptime
            report(.pressure)
        } catch LocalMandarin.Issue.cancelled {
            return
        } catch DialogueModelInstaller.Failure.noSpace {
            report(.storage)
        } catch is DialogueModelInstaller.Failure {
            unavailable.insert(request.key)
            failedGeneration = sharedStore?.published()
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

    private func remember(_ url: URL, size: Int) {
        guard indexed else { return }
        if let old = counted[url] { byteCount -= old }
        byteCount += size
        counted[url] = size
        recent.removeAll { $0 == url }
        recent.append(url)
    }

    /// Rebuild the bounded LRU lazily. Only private generated WAVs are evicted.
    private func commit(_ data: Data, to url: URL) throws {
        let files = FileManager.default
        try files.createDirectory(at: rendered, withIntermediateDirectories: true)
        if !indexed {
            let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
            let list = try files.contentsOfDirectory(at: rendered, includingPropertiesForKeys: Array(keys))
            let rows: [(URL, Int, Date)] = list.compactMap { item in
                guard item.lastPathComponent.range(of: "^[0-9a-f]{64}[.]wav$", options: .regularExpression) != nil,
                      let stat = try? item.resourceValues(forKeys: keys), stat.isRegularFile == true,
                      let size = stat.fileSize else { return nil }
                return (item, size, stat.contentModificationDate ?? .distantPast)
            }
            indexed = true
            for row in rows.sorted(by: { $0.2 < $1.2 }) { remember(row.0, size: row.1) }
        }
        guard data.count <= capacity else { throw DialogueModelInstaller.Failure.noSpace }
        while byteCount + data.count > capacity, let oldest = recent.first {
            if files.fileExists(atPath: oldest.path) { try files.removeItem(at: oldest) }
            byteCount -= counted.removeValue(forKey: oldest) ?? 0
            recent.removeFirst()
        }
        try data.write(to: url, options: .atomic)
        remember(url, size: data.count)
    }

    #if VOICE_DIAGNOSTICS && os(macOS)
    func checkStorage(for cue: SpeechCue, wave: Data, source: URL) throws {
        guard let request = Request(cue), let url = file(request.key,recording:source) else {
            throw DialogueModelInstaller.Failure.invalid
        }
        try queue.sync { try commit(wave,to:url) }
    }

    func finishQueuedWork() { predictions.wait(); queue.sync {} }
    #endif
}
