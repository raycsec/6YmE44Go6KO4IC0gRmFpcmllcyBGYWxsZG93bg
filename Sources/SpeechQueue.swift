import Foundation

/// A preload request refers to a precise cue. A future on-device voice
/// provider can consume the text, speaker and original take of the same cue.
struct SpeechCue: Equatable, Sendable {
    let id: String
    let take: String
    let actor: String
    let text: String
    let language: VoiceLanguage
}

extension ReaderCore {
    /// Inspect the existing route on a copy. Stop before an unmade decision,
    /// a change of scene, or a terminal. Nothing is appended to the backlog.
    func upcomingSpeech(_ options: Preferences, limit: Int, lookahead: Int = 12) -> [SpeechCue] {
        guard limit > 0, lookahead > 0, !awaitingChoice, !finished, let chapter = scene?.id else { return [] }
        var preview = self
        var requests: [SpeechCue] = []
        for _ in 0..<min(lookahead,32) {
            do { try preview.advance() } catch { break }
            guard !preview.finished, !preview.awaitingChoice, preview.scene?.id == chapter,
                  let line = preview.current else { break }
            let actor = line.audioIdentity
            guard let take = line.voice?.clean,
                  options.effectiveVolume(actor,channel:line.voiceChannel) > 0 else { continue }
            requests.append(SpeechCue(id:line.id,take:take,actor:actor,text:line.zh,
                                      language:options.language(for:actor)))
            if requests.count >= min(limit,6) { break }
        }
        return requests
    }
}

/// Immutable AAC byte cache. No players, file handles or decoded PCM are
/// kept alive. All disk I/O runs off the main and audio render threads.
final class VoiceWindow: @unchecked Sendable {
    private struct Version: Equatable {
        let size: Int
        let modified: Date
        let inode: UInt64
        init?(_ url: URL, ceiling: Int) {
            guard url.isFileURL,
                  let attributes = try? FileManager.default.attributesOfItem(atPath:url.path),
                  let length = attributes[.size] as? NSNumber,
                  let date = attributes[.modificationDate] as? Date,
                  length.intValue > 0, length.intValue <= ceiling else { return nil }
            size = length.intValue
            modified = date
            inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
        }
    }
    private struct Entry {
        let version: Version
        let data: Data
        var tick: UInt64
    }
    private let lock = NSLock()
    private let worker = DispatchQueue(label:"reader.speech.preload",qos:.utility)
    private let byteLimit: Int
    private let itemLimit: Int
    private var ledger: [URL:Entry] = [:]
    private var total = 0
    private var serial: UInt64 = 0
    private var generation: UInt64 = 0
    private var reads = 0
    private var hits = 0
    private var requests = 0

    var hitPercent: Int? {
        locked { requests > 0 ? Int((Double(hits) * 100 / Double(requests)).rounded()) : nil }
    }

    init(bytes: Int = 6 * 1024 * 1024, clips: Int = 8) {
        byteLimit = max(1,bytes)
        itemLimit = max(1,clips)
    }

    private func locked<T>(_ task: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return task()
    }
    var stats: (clips:Int, bytes:Int, reads:Int, hits:Int) {
        locked { (ledger.count,total,reads,hits) }
    }
    private func discard(_ key:URL) {
        if let old = ledger.removeValue(forKey:key) { total -= old.data.count }
    }
    func cancel(purge: Bool = false) {
        locked {
            generation &+= 1
            if purge {
                ledger.removeAll()
                total = 0
            }
        }
    }

    /// Call on the player control queue. A miss falls through to ordinary
    /// file playback immediately, even when the worker is opening this file.
    func take(_ key: URL) -> Data? {
        guard let prior = locked({ () -> Version? in
            requests += 1
            return ledger[key]?.version
        }) else { return nil }
        let fresh = Version(key,ceiling:byteLimit)
        return locked {
            guard var entry = ledger[key], entry.version == prior else { return nil }
            guard prior == fresh else { discard(key); return nil }
            serial &+= 1
            entry.tick = serial
            ledger[key] = entry
            hits += 1
            return entry.data
        }
    }

    func schedule(_ list: [SpeechCue], paths: MediaPaths) {
        let ticket = locked { () -> UInt64 in
            generation &+= 1
            return generation
        }
        guard !list.isEmpty else { return }
        worker.async { [weak self] in
            guard let self else { return }
            for cue in list.prefix(self.itemLimit) {
                guard self.locked({ self.generation == ticket }) else { return }
                guard let clip = paths.clips(cue.take,preferred:cue.language).first else { continue }
                self.warm(clip.url,ticket:ticket)
            }
        }
    }

    private func warm(_ key:URL,ticket:UInt64) {
        guard let version = Version(key,ceiling:min(byteLimit,2*1024*1024)) else { return }
        let needed = locked { generation == ticket && ledger[key]?.version != version }
        guard needed, let data = try? Data(contentsOf:key),
              data.count == version.size, Version(key,ceiling:byteLimit) == version else { return }
        locked {
            guard generation == ticket else { return }
            discard(key)
            while total + data.count > byteLimit || ledger.count >= itemLimit {
                guard let oldest = ledger.min(by: { $0.value.tick < $1.value.tick })?.key else { return }
                discard(oldest)
            }
            serial &+= 1
            ledger[key] = Entry(version:version,data:data,tick:serial)
            total += data.count
            reads += 1
        }
    }
    #if !os(iOS)
    /// For deterministic command-line checks only.
    func waitForScheduledReads() { worker.sync {} }
    #endif
}

