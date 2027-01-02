import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif
#if canImport(Darwin)
import Darwin
#endif

/// The studio writes a permit only for isolated, individually matched dialogue.
/// An edited caption, actor or recording invalidates it. Unmarked dialogue,
/// breaths, crowd voices, cries, mixed takes and effects use the original audio.
struct SpeechPermit: Decodable, Hashable, Sendable {
    let project: String
    let id: String
    let take: String
    let actor: String
    let caption: String
    let input: String
    let sourceSHA256: String
    var originalJapanese: String? = nil

    /// A deterministic filename, not an integrity check. The source is pinned independently.
    static func destination(prefix: String, id: String, text: String) -> String? {
        guard !id.isEmpty, id.utf8.allSatisfy({ byte in
            (48...57).contains(byte) || (65...90).contains(byte) ||
            (97...122).contains(byte) || [45,46,95].contains(byte)
        }) else { return nil }
        var stamp: UInt64 = 14695981039346656037
        for byte in (id + "\0" + text).utf8 { stamp = (stamp ^ UInt64(byte)) &* 1099511628211 }
        let hex = String(stamp, radix:16)
        let key = prefix + id + "." + String(repeating:"0", count:16-hex.count) + hex
        return key.utf8.count <= 160 ? key : nil
    }

    func matches(_ line: Dialogue, project active: String) -> Bool {
        guard project == active, Story.validID(project), id == line.id, !id.isEmpty,
              take == line.voice, !take.isEmpty, actor == line.audioIdentity, !actor.isEmpty,
              actor.caseInsensitiveCompare(NarrationCatalog.actor) != .orderedSame,
              !NarrationCatalog.reservedReferences.contains(sourceSHA256),
              line.ja?.clean != nil, line.ja == originalJapanese, line.zh == caption, (1...72).contains(input.count),
              NarrationPhrasing.readable(input, allowKana:false),
              !input.contains("<"), !input.contains(">"),
              sourceSHA256.utf8.count == 64 else { return false }
        return sourceSHA256.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

/// A reference is an input to synthesis, never an alternative playback file.
/// Match an explicit project-local cast identity and channel. A second cast
/// for the same bilingual part invalidates implicit selection for that part.
struct RoleSpeechIndex: Sendable {
    private struct Part: Hashable, Sendable {
        let name: String
        let original: String
        init?(_ line: Dialogue) {
            guard let name = line.name?.clean, let original = line.nameJa?.clean else { return nil }
            self.name = name
            self.original = original
        }
    }

    /// Equal contours receive the same score as the original scan. Retain the
    /// earliest recording at each length to make ties independent of hash order.
    private struct Melody: Sendable {
        struct Sample: Sendable {
            let length: Int
            let ordinal: Int
        }

        // The ordered buckets contain at most one entry per observed length.
        // There are five distinct punctuation marks and an unmarked contour.
        private var buckets: [UInt32:[Sample]] = [:]

        private static func contour(_ text: String) -> UInt32 {
            for scalar in text.unicodeScalars.reversed() {
                switch scalar.value {
                case 0x21, 0x3F, 0x2026, 0xFF01, 0xFF1F: return scalar.value
                default: continue
                }
            }
            return 0
        }

        private static func insertion(_ length: Int, in rows: [Sample]) -> Int {
            var first = 0, end = rows.count
            while first < end {
                let middle = first + (end - first) / 2
                if rows[middle].length < length { first = middle + 1 }
                else { end = middle }
            }
            return first
        }

        mutating func record(_ text: String, ordinal: Int) {
            let tag = Self.contour(text)
            let length = text.count
            let index = Self.insertion(length, in: buckets[tag] ?? [])
            if let rows = buckets[tag], index < rows.count, rows[index].length == length { return }
            buckets[tag,default:[]].insert(Sample(length:length,ordinal:ordinal), at:index)
        }

        func closest(to text: String) -> Int? {
            let tag = Self.contour(text)
            let length = text.count
            var best: (score: Int, ordinal: Int)?
            for (kind,rows) in buckets {
                let penalty = kind == tag ? 0 : 24
                if let best, penalty > best.score { continue }
                let offset = Self.insertion(length, in:rows)
                // In a sorted bucket only the two lengths bracketing the target can win.
                for pos in max(0,offset - 1)..<min(rows.count,offset + 1) {
                    let sample = rows[pos]
                    let rank = (abs(length - sample.length) + penalty, sample.ordinal)
                    if rank.0 == 0 { return rank.1 }
                    if rank < (best ?? (Int.max,Int.max)) { best = rank }
                }
            }
            return best?.ordinal
        }
    }

    private struct Cast: Sendable {
        let channel: Int
        let actor: String
        var permits: [SpeechPermit] = []
        var japanese = Melody()
        var chinese = Melody()

        mutating func add(_ permit: SpeechPermit) {
            japanese.record(permit.originalJapanese ?? "", ordinal:permits.count)
            chinese.record(permit.input, ordinal:permits.count)
            permits.append(permit)
        }

        func closest(to sentence: String, language: VoiceLanguage, excluding target:String? = nil) -> SpeechPermit? {
            let index = language == .ja ? japanese : chinese
            guard let entry = index.closest(to:sentence) else { return nil }
            let best = permits[entry]
            guard let target, best.take.caseInsensitiveCompare(target) == .orderedSame else { return best }
            return permits.first { $0.take.caseInsensitiveCompare(target) != .orderedSame }
        }
    }

    /// Only a production-selected, single-speaker example can supply timbre.
    /// The digest pins the complete table for this work, not a path from
    /// Documents. Missing/damaged metadata disables this optional source only.
    private static func authorized(_ project:String, table:URL?) -> [String:String] {
        #if canImport(CryptoKit)
        let approvedTables: Set<String> = [
            "2610477dfa3ff4de6722510b665935e97f6635df60e6331f774589090f3c62ec",
            "6300100ed4f2aa95e58fde63bca18092d995c9f3fa69f20905847f163b85e845",
            "fc0f006ab8bd213e8d906bd21f4c92ae077c26a562abd9d1d6a22fe650a4ceaa",
            "a4be24ce6bdfca24ec0d3de2c2a753c16b0d1accc977649209f90679d47e4aa1",
            "880637a786ee5ac553c44686844705038f110f67fe941dbd8dd7142df08abe5f",
            "db8ea19c95dcc64c43a6f6ad287aa4a04fa577eca73cf695ffd6ca107fea9b98",
            "f7b5645db7a5fade32e9c92b32adac06e9d93679ede81b45bca19a4bafabe0ce",
            "aed9588a10b80ec2a0d650cc2c9889cd3df180b4449d8f6f4606a335fcd9de4f"
        ]
        guard let table, table.isFileURL,
              let attrs=try? FileManager.default.attributesOfItem(atPath:table.path),
              (attrs[.type] as? FileAttributeType) == .typeRegular,
              let bytes=attrs[.size] as? NSNumber, (1...131_072).contains(bytes.intValue),
              let data=try? Data(contentsOf:table,options:.mappedIfSafe), data.count==bytes.intValue,
              approvedTables.contains(SHA256.hash(data:data).map({ String(format:"%02x",$0) }).joined())
        else { return [:] }
        // Every row also carries the exact active project and its byte length.
        let prefix="des1.\(project.utf8.count).\(project).c."
        var entries=[String:String]()
        for row in String(decoding:data,as:UTF8.self).split(separator:"\n") {
            let fields=row.split(separator:"\t",omittingEmptySubsequences:false)
            guard fields.count==2, entries.count<512, fields[0].hasPrefix(prefix),
                  fields[0].utf8.count<=160, fields[1].utf8.count==64,
                  entries.updateValue(String(fields[1]),forKey:String(fields[0])) == nil else { return [:] }
        }
        return entries
        #else
        return [:]
        #endif
    }

    private struct Identity: Hashable, Sendable {
        let part: Part
        let actor: String
        let channel: Int?
        init?(_ line:Dialogue) {
            guard let part=Part(line), !line.audioIdentity.isEmpty,
                  line.audioIdentity.caseInsensitiveCompare(NarrationCatalog.actor) != .orderedSame else { return nil }
            self.part=part
            actor=line.audioIdentity
            channel=line.voiceChannel
        }
    }
    private let pins: [String:String]
    private var anchored: [Identity:String] = [:]
    private let project: String
    private let recorded: Set<String>
    private let recordedJapanese: Set<String>
    fileprivate let supplemental: Set<String>
    private var references: [Part:Cast] = [:]
    private var ambiguous: Set<Part> = []

    init(project: String, recordings: Set<String> = [], japanese: Set<String> = [],
         castTable:URL? = nil) {
        pins=Self.authorized(project,table:castTable)
        self.project = project
        let prefix = "des1.\(project.utf8.count).\(project).c."
        recorded = recordings.filter { $0.hasPrefix(prefix) }
        let japanesePrefix = "des1.\(project.utf8.count).\(project).j."
        recordedJapanese = japanese.filter { $0.hasPrefix(japanesePrefix) }
        supplemental = recordings.filter { $0.hasPrefix("dub1.zh.") }
    }

    /// A finished studio take can be played without a model or a borrowed reference.
    /// The stamp covers both names, the mixer identity and the original caption.
    func designed(for line: Dialogue, project active: String, language: VoiceLanguage) -> String? {
        let takes = language == .ja ? recordedJapanese : recorded
        guard !takes.isEmpty, let key=designKey(line,project:active,language:language),
              takes.contains(key) else { return nil }
        return key
    }

    private func designKey(_ line:Dialogue, project active:String, language:VoiceLanguage) -> String? {
        guard active == project,
              line.voice == nil, line.localSpeech == nil,
              let caption = language == .ja ? line.ja : line.zh, caption.clean != nil,
              let part=Part(line), NarrationKind.classify(line) == .namedDialogue else { return nil }
        // A different translation must never select the other language's take.
        let text = [part.name,part.original,line.audioIdentity,caption].joined(separator:"\0")
        let code = language == .ja ? "j" : "c"
        let prefix = "des1.\(project.utf8.count).\(project).\(code)."
        return SpeechPermit.destination(prefix:prefix,id:line.id,text:text)
    }

    /// Called only after matching the exact Mandarin take against this line.
    /// Reject an ambiguous identity instead of choosing by iteration order.
    mutating func observeDesign(_ line:Dialogue, take:String) {
        guard pins[take] != nil, let identity=Identity(line),
              designed(for:line,project:project,language:.zh)==take else { return }
        if let prior=anchored[identity], prior != take { anchored[identity]="" }
        else { anchored[identity]=take }
    }

    /// Keep the destination stable while a title gains or loses a recording.
    /// A translated take, its source and its playback fallback are distinct.
    func japanesePair(for line:Dialogue, project active:String) -> (target:String, chinese:String)? {
        guard let chinese=designed(for:line,project:active,language:.zh),
              let target=designKey(line,project:active,language:.ja) else { return nil }
        return (target,chinese)
    }

    func hasJapanese(_ key:String) -> Bool { recordedJapanese.contains(key) }

    // The studio take is still the requested destination. A donor is used
    // only when it matches this character, project and channel, and can
    // never appear in the list of playback candidates.
    private func independent(_ line:Dialogue, target:String, language:VoiceLanguage,
                             voice:Cast?) -> (permit:SpeechPermit,reference:String)? {
        guard let text=(language == .ja ? line.ja : line.zh)?.clean,
              let identity=Identity(line) else { return nil }
        if language == .ja {
            guard NarrationPhrasing.japanese(text) != nil else { return nil }
        } else {
            guard text.count <= 96, text.utf8.count <= 512, !text.contains("<"), !text.contains(">"),
                  NarrationPhrasing.readable(text,allowKana:false) else { return nil }
        }
        guard (actor(for:line) ?? line.audioIdentity) == identity.actor else { return nil }
        let reference:String, digest:String
        if let voice, voice.actor == identity.actor,
           let sample=voice.closest(to:text,language:language,excluding:target) {
            reference=sample.take
            digest=sample.sourceSHA256
        } else {
            guard let recorded=anchored[identity], let pin=pins[recorded] else { return nil }
            reference=recorded
            digest=pin
        }
        guard target.caseInsensitiveCompare(reference) != .orderedSame,
              !NarrationCatalog.reservedReferences.contains(digest) else { return nil }
        let permit=SpeechPermit(project:project,id:line.id,take:target,actor:identity.actor,
                                caption:text,input:text,sourceSHA256:digest,originalJapanese:line.ja)
        return (permit,reference)
    }

    // A missing original must not turn an effect, group, edited line or
    // unknown speaker into a solo. Reuse only individually approved script
    // lines. The selected sentence is excluded as its own timbre source.
    fileprivate func missingOriginal(_ line:Dialogue, project active:String, language:VoiceLanguage)
        -> (permit:SpeechPermit,reference:String)? {
        guard active == project, let entry=line.localSpeech, entry.matches(line,project:active),
              let part=Part(line), let channel=line.voiceChannel, channel > 0,
              !ambiguous.contains(part), let cast=references[part], cast.channel == channel,
              cast.actor == entry.actor else { return nil }
        return independent(line,target:entry.take,language:language,voice:cast)
    }

    fileprivate func japanesePermit(_ line:Dialogue, target:String) -> (permit:SpeechPermit,reference:String)? {
        independent(line,target:target,language:.ja,voice:sources(for:line))
    }

    mutating func observe(_ line: Dialogue) {
        guard let key = line.voice?.clean, let part = Part(line),
              !ambiguous.contains(part) else { return }
        // Every spoken line constrains the cast identity, including lines that
        // are unsuitable for synthesis. A conflict permanently excludes the part.
        let actor = line.audioIdentity
        guard let channel = line.voiceChannel, channel > 0,
              references[part].map({ $0.channel == channel && $0.actor == actor }) ?? true else {
            ambiguous.insert(part)
            references[part] = nil
            return
        }
        if references[part] == nil { references[part] = Cast(channel:channel,actor:actor) }
        guard let permit = line.localSpeech, permit.matches(line,project:project),
              permit.take == key else { return }
        references[part]?.add(permit)
    }

    private func sources(for line: Dialogue) -> Cast? {
        guard line.voice == nil, line.localSpeech == nil,
              let part = Part(line), let pool = references[part], !pool.permits.isEmpty,
              line.voiceChannel == nil || line.voiceChannel == pool.channel,
              line.voiceRole == nil || pool.actor == line.audioIdentity,
              NarrationKind.classify(line) == .namedDialogue else { return nil }
        return pool
    }

    func actor(for line: Dialogue) -> String? {
        guard let source=sources(for:line) else { return nil }
        // A Japanese-only studio addition must preserve the existing
        // dub1 Mandarin mixer's identity and per-speaker language override.
        if source.actor != line.audioIdentity,
           designed(for:line,project:project,language:.zh) != nil { return line.audioIdentity }
        return source.actor
    }

    func binding(for line: Dialogue, project active: String,
                 language: VoiceLanguage) -> (permit: SpeechPermit, reference: String)? {
        if language == .ja, let pair=japanesePair(for:line,project:active) {
            return japanesePermit(line,target:pair.target)
        }
        if let target=designed(for:line, project:active, language:language) {
            return independent(line,target:target,language:language,voice:sources(for:line))
        }
        guard active == project, let pool = sources(for:line), !line.id.isEmpty,
              let text = (language == .ja ? line.ja : line.zh)?.clean,
              (1...96).contains(text.count), text.utf8.count <= 512 else { return nil }
        switch language {
        case .ja:
            // Match the independent speaker renderer's Japanese phrasing limit.
            guard NarrationPhrasing.japanese(text) != nil else { return nil }
        case .zh:
            guard !text.contains("<"), !text.contains(">"),
                  NarrationPhrasing.readable(text, allowKana:false) else { return nil }
        }
        guard let source = pool.closest(to:text,language:language) else { return nil }
        guard let key = SpeechPermit.destination(prefix:"dub1." + language.rawValue + ".",
                                                  id:line.id, text:source.actor + "\0" + text),
              key != source.take else { return nil }
        let permit = SpeechPermit(project:project, id:line.id, take:key, actor:source.actor,
                                  caption:text, input:text, sourceSHA256:source.sourceSHA256,
                                  originalJapanese:line.ja)
        return (permit, source.take)
    }
}

/// Route preview, playback and replay all use this same identity.
struct SpeechCue: Equatable, Sendable {
    let id: String
    let take: String
    let actor: String
    let text: String
    let language: VoiceLanguage
    let permit: SpeechPermit?
    let narrationReference: String?
    let isNarration: Bool
    let roleReference: String?
    // An implicit playback fallback, never a synthesis input or a preview.
    private(set) var sameLineChinese: String? = nil
    private let recordingOnly: Bool
    // Only carried by the same ticket after every permitted same-line recording
    // failed before playback. Never blacklist a file for a later replay.
    private(set) var rejected: [VoiceWindow.Version]? = nil
    func recordingStillRejected(in paths: MediaPaths) -> Bool {
        guard let rejected else { return true }
        let current = clips(in:paths).filter { $0.language == language }
        return !current.isEmpty && current.count == rejected.count &&
            zip(current, rejected).allSatisfy { clip, expected in
                clip.language == language && clip.url == expected.url &&
                clip.url.deletingPathExtension().lastPathComponent == take &&
                VoiceWindow.Version(clip.url,ceiling:expected.size) == expected
            }
    }

    func retrying(_ failed:[VoiceWindow.Version], line:Dialogue, index:StoryIndex) -> Self? {
        guard rejected == nil, !failed.isEmpty, canRetryRecording,
              line.id == id, failed.allSatisfy({ $0.url.deletingPathExtension().lastPathComponent == take })
        else { return nil }
        let project=index.story.projectID
        // Re-run the normal missing-recording policy. Never issue a grant here.
        var retry = self
        if isNarration {
            guard line.voice == nil, permit == nil, roleReference == nil, actor == NarrationCatalog.actor,
                  let fallback = index.narration.binding(for:line,in:project,language:language,
                      available:{ $0 != take }), fallback.take == take,
                  fallback.reference == EmbeddedSpeech.key,
                  fallback.permit?.sourceSHA256 == EmbeddedSpeech.digest,
                  let permitted = SpeechCue(line:line,project:project,language:language,
                      narration:index.narration.unrecorded),
                  permitted.permit == fallback.permit else { return nil }
            retry = permitted
        } else if let key = line.voice?.clean {
            guard key == take, let entry=line.localSpeech, entry.matches(line,project:project) else { return nil }
            if let roleReference {
                guard let replacement=index.roles.missingOriginal(line,project:project,language:language),
                      replacement.permit == permit, replacement.reference == roleReference else { return nil }
            } else {
                guard language == .zh, entry == permit else { return nil }
            }
        } else {
            guard roleReference != nil, permit != nil,
                  SpeechCue(line:line,project:project,language:language,roles:index.roles,
                            allowSameLineChinese:sameLineChinese != nil) == self
            else { return nil }
        }
        guard let grant=retry.permit, grant.project==project, grant.id==id, grant.take==take,
              grant.actor==actor, retry.id==id, retry.take==take, retry.actor==actor,
              retry.text==text, retry.language==language, retry.isNarration==isNarration else { return nil }
        retry.rejected=failed
        return retry
    }

    var requiresSynthesis: Bool { isNarration || roleReference != nil }

    // A same-line Mandarin permit uses the matching original as its input.
    // Keep that source available if only the preferred recording failed.
    var canRetryRecording: Bool {
        !recordingOnly && (requiresSynthesis || (language == .zh && permit != nil && permit?.take == take &&
                              permit?.actor == actor && permit?.id == id))
    }

    /// Route previews check mutable takes before skipping speculative
    /// work. Actual playback still checks the live recording before synthesis.
    init?(line: Dialogue, project: String, language: VoiceLanguage, narration: NarrationCatalog? = nil,
          roles: RoleSpeechIndex? = nil, preparedChinese: Set<String>? = nil,
          paths: MediaPaths? = nil, sources: MediaPaths.VoiceSources? = nil,
          allowSameLineChinese: Bool = false, selectedLanguage: VoiceLanguage? = nil) {
        recordingOnly = selectedLanguage.map { $0 != language } ?? false
        id = line.id
        text = language == .ja ? (line.ja ?? "") : line.zh
        self.language = language
        func available(_ name: String) -> Bool {
            guard let paths else { return true }
            if let present = sources?.presence(of:name, language:language, in:paths) { return present }
            return paths.voiceClip(name, language:language) != nil
        }
        // An implicit same-line language fallback may use a recording.
        // It must never warm, render or repair audio in a different language.
        if recordingOnly {
            guard language == .zh, line.voice == nil else { return nil }
            if let alternate=roles?.designed(for:line,project:project,language:.zh) {
                take = alternate
                actor = roles?.actor(for:line) ?? line.audioIdentity
                isNarration = false
            } else {
                guard let alternate=narration?.binding(for:line,in:project,language:.zh),
                      alternate.recorded || available(alternate.take) else { return nil }
                take = alternate.take
                actor = NarrationCatalog.actor
                isNarration = true
            }
            permit = nil
            roleReference = nil
            narrationReference = nil
            return
        }
        guard let key = line.voice?.clean else {
            if language == .ja, let roles, let pair=roles.japanesePair(for:line,project:project) {
                let prepared = preparedChinese != nil && roles.hasJapanese(pair.target) && available(pair.target)
                let grant = prepared ? nil : roles.japanesePermit(line,target:pair.target)
                actor=line.audioIdentity
                take=pair.target
                sameLineChinese=allowSameLineChinese ? pair.chinese:nil
                permit=grant?.permit
                roleReference=grant?.reference
                isNarration=false
                narrationReference=nil
                return
            }
            if let recording = roles?.designed(for:line,project:project,language:language) {
                // The key is bound to the authored names. The mixer keeps
                // the same cast alias as this line's existing Mandarin route.
                let grant = preparedChinese != nil && available(recording) ? nil :
                    roles?.binding(for:line,project:project,language:language)
                actor = roles?.actor(for:line) ?? line.audioIdentity
                take = recording
                permit = grant?.permit
                roleReference = grant?.reference
                isNarration = false
                narrationReference = nil
                return
            }
            if let resolved = roles?.binding(for:line, project:project, language:language) {
                actor = resolved.permit.actor
                take = resolved.permit.take
                let recorded = preparedChinese != nil && language == .zh &&
                    roles?.supplemental.contains(resolved.permit.take) == true &&
                    available(resolved.permit.take)
                permit = recorded ? nil : resolved.permit
                roleReference = resolved.reference
                isNarration = false
                narrationReference = nil
                return
            }
            roleReference = nil
            guard let bound = narration?.binding(for:line, in:project, language:language,
                                                  available:available) else { return nil }
            take = bound.take
            actor = NarrationCatalog.actor
            isNarration = true
            // The fast key set is a startup snapshot. A valid, newly visible
            // take must not consume a synthesis slot or set a missing-file hint.
            let restored = language == .zh && !bound.recorded &&
                paths?.voiceClip(bound.take,language:language) != nil
            narrationReference = restored ? nil : bound.reference
            permit = restored ? nil : bound.permit
            return
        }
        take = key
        actor = line.audioIdentity
        isNarration = false
        narrationReference = nil
        // Previewing a recorded line must not spend a prediction slot.
        // On demand retain a verified grant in case the decoder rejects it.
        if language == .ja {
            let prepared = preparedChinese != nil && available(key)
            let recovery = prepared ? nil : roles?.missingOriginal(line,project:project,language:.ja)
            permit = recovery?.permit
            roleReference = recovery?.reference
        } else if preparedChinese?.contains(key) != true || !available(key),
                  let entry=line.localSpeech, entry.matches(line,project:project) {
            // Prefer the exact Japanese take as before. If that input was
            // removed too, never substitute another line as playback audio.
            if let paths, paths.voiceClip(key,language:.ja) == nil,
               let recovery=roles?.missingOriginal(line,project:project,language:.zh) {
                permit = recovery.permit
                roleReference = recovery.reference
            } else {
                permit = entry
                roleReference = nil
            }
        } else {
            permit = nil
            roleReference = nil
        }
    }

    func clips(in paths: MediaPaths) -> [MediaPaths.VoiceClip] {
        // A donor or narrator in another language can never back this take.
        let allowOriginal = !requiresSynthesis && !take.hasPrefix("des1.")
        return paths.clips(take, preferred:language, allowJapaneseFallback:allowOriginal)
    }
}

enum NarrationMode: String, CaseIterable, Identifiable {
    case follow, ja, zh, off
    var id: String { rawValue }
    var label: String {
        switch self {
        case .follow: return "跟随默认"
        case .ja: return "日语旁白"
        case .zh: return "中文旁白"
        case .off: return "关闭旁白"
        }
    }
}

extension Preferences {
    var narrationMode: NarrationMode {
        get {
            let choice = perSpeaker[NarrationCatalog.actor]
            if narratorEnabled == false || (narratorEnabled == nil && choice == .ja) { return .off }
            switch choice {
            case .ja: return .ja
            case .zh: return .zh
            case nil: return .follow
            }
        }
        set {
            narratorEnabled = newValue != .off
            switch newValue {
            case .ja: perSpeaker[NarrationCatalog.actor] = .ja
            case .zh: perSpeaker[NarrationCatalog.actor] = .zh
            case .follow, .off: perSpeaker[NarrationCatalog.actor] = nil
            }
        }
    }

    func speechLanguage(for actor: String) -> VoiceLanguage {
        guard actor == NarrationCatalog.actor else { return language(for:actor) }
        switch narrationMode {
        case .follow, .off: return voice
        case .ja: return .ja
        case .zh: return .zh
        }
    }
}

/// Inspect the route only once. File reads and predictions have separate costs.
/// A loop back to the current take must not consume another position.
struct VoiceRoutePreview {
    let limit: Int
    let current: SpeechCue?
    private(set) var files: [SpeechCue] = []
    private(set) var predictions: [SpeechCue] = []

    init(limit:Int, current:SpeechCue?) {
        self.limit = min(SpeechOptions.maximumPreload,max(0,limit))
        self.current = current
        files.reserveCapacity(self.limit)
        predictions.reserveCapacity(self.limit)
    }

    mutating func visit(_ cue: SpeechCue) {
        // The current line keeps synthesis authorization for a last-minute
        // fallback. An installed preview can omit that permit for the same take.
        guard cue.id != current?.id || cue.take != current?.take ||
              cue.language != current?.language || cue.actor != current?.actor else { return }
        if files.count < limit, !files.contains(cue) { files.append(cue) }
        guard let permit=cue.permit, permit != current?.permit, predictions.count < limit,
              !predictions.contains(where:{ $0.permit == permit }) else { return }
        predictions.append(cue)
    }
}

extension ReaderCore {
    /// Inspect the existing route on a copy. Stop before an unmade decision,
    /// a change of scene, or a terminal. Nothing is appended to the backlog.
    func upcomingSpeech(_ options: Preferences, limit: Int, lookahead: Int = 32,
                        paths: MediaPaths? = nil) -> [SpeechCue] {
        speechRoute(options,limit:limit,current:nil,includePredictions:false,
                    lookahead:lookahead,paths:paths).files
    }

    func speechRoute(_ options:Preferences, limit:Int, current:SpeechCue?, includePredictions:Bool,
                     lookahead:Int = 32, paths:MediaPaths? = nil,
                     canProvide:(SpeechPermit)->Bool = { _ in true }) -> VoiceRoutePreview {
        var requests = VoiceRoutePreview(limit:limit,current:current)
        guard limit > 0, lookahead > 0, !awaitingChoice, !finished, let chapter = scene?.id else { return requests }
        var preview = self
        for _ in 0..<min(lookahead,32) {
            do { try preview.advance() } catch { break }
            guard !preview.finished, !preview.awaitingChoice, preview.scene?.id == chapter,
                  let line = preview.current else { break }
            let actor = index.speechIdentity(for:line)
            guard actor != NarrationCatalog.actor || options.narrationMode != .off,
                  options.effectiveVolume(actor,channel:line.voiceChannel,
                                          independent:index.story.theme?.mix?.independentChannels == true) > 0,
                  let cue = SpeechCue(line: line, project: preview.index.story.projectID,
                                      language: index.playbackLanguage(for:line,actor:actor,prefs:options,
                                                                       paths:paths,canProvide:canProvide),
                                      narration:index.narration,
                                      roles:index.roles, preparedChinese:index.chineseClips,
                                      paths:paths, sources:index.voiceSources, allowSameLineChinese:true,
                                      selectedLanguage:options.speechLanguage(for:actor)) else { continue }
            // A script loop can revisit a line before the next distinct take.
            // Deduplicate only the preview; playback itself still follows every visit.
            requests.visit(cue)
            if requests.files.count == requests.limit &&
               (!includePredictions || requests.predictions.count == requests.limit) { break }
        }
        return requests
    }
}

/// Mixer time only. Turning on auto mid-line gives the pending take its own
/// allowance. Time spent suspended or in the background is never charged.
struct SpeechWaitClock: Sendable {
    private(set) var activeSince: UInt64?
    private var accumulated: UInt64 = 0
    private var automaticStart: UInt64?
    private let manualEnd: TimeInterval = 31

    // Keep absolute uptime and partial intervals in monotonic nanoseconds.
    // Only convert the small remaining interval back to seconds for Dispatch.
    static var now: UInt64 { DispatchTime.now().uptimeNanoseconds }

    init(now:UInt64, paused:Bool, automatic:Bool) {
        activeSince = paused ? nil : now
        automaticStart = automatic ? 0 : nil
    }

    private func elapsedTicks(at now:UInt64) -> UInt64 {
        guard let start = activeSince, now >= start else { return accumulated }
        let (sum,overflow) = accumulated.addingReportingOverflow(now-start)
        return overflow ? .max : sum
    }

    func elapsed(at now:UInt64) -> TimeInterval {
        Double(elapsedTicks(at:now)) * 1e-9
    }

    mutating func pause(at now:UInt64) {
        accumulated = elapsedTicks(at:now)
        activeSince = nil
    }

    mutating func resume(at now:UInt64) {
        if activeSince == nil { activeSince = now }
    }

    mutating func setAutomatic(_ on:Bool, at now:UInt64) {
        guard on != (automaticStart != nil) else { return }
        automaticStart = on ? elapsedTicks(at:now) : nil
    }

    func remaining(at now:UInt64) -> TimeInterval {
        let budget = automaticStart == nil ? manualEnd : SpeechOptions.automaticAllowance
        let limit = UInt64((budget * 1e9).rounded())
        let elapsed = elapsedTicks(at:now)
        let start = automaticStart ?? 0
        let spent = elapsed > start ? elapsed-start : 0
        return spent > limit ? -Double(spent-limit) / 1e9 : Double(limit-spent) / 1e9
    }

    func expired(at now:UInt64) -> Bool { remaining(at:now) < 0 }
}

/// Weak registrations for the in-memory lookup tables only. NSCache permits
/// removal on the serial synthesis worker while a renderer holds a cache hit.
/// Displayed frames, in-flight Metal commands, decoders and playback keep
/// their own references. No actor waits, render cancellations or disk writes.
final class VoiceCacheRelief: @unchecked Sendable {
    private struct Entry {
        weak var owner: AnyObject?
        let evict: () -> Void
    }
    private static let pool = VoiceCacheRelief()
    private let lock = NSLock()
    private var entries: [Entry] = []

    private init() {}

    static func track<K: AnyObject, V: AnyObject>(_ cache: NSCache<K,V>) -> NSCache<K,V> {
        let entry = Entry(owner: cache, evict: { [weak cache] in cache?.removeAllObjects() })
        pool.lock.lock()
        pool.entries.removeAll { $0.owner == nil }
        pool.entries.append(entry)
        pool.lock.unlock()
        return cache
    }

    /// Called only under admission pressure. Release outside the registry
    /// lock, as the last reference may run a framework deinitializer.
    static func trim() {
        pool.lock.lock()
        let snapshot = pool.entries
        pool.lock.unlock()
        for entry in snapshot { entry.evict() }
    }
}

/// Bounded audio byte cache. No players, file handles or decoded PCM are
/// kept alive. All disk I/O runs off the main and audio render threads.
final class VoiceWindow: @unchecked Sendable {
    struct Version: Equatable, Sendable {
        let url: URL
        let size: Int
        let inode: UInt64
        #if canImport(Darwin)
        private let device: Int64
        private let writtenSeconds, writtenNanos, changeSeconds, changeNanos: Int
        #else
        private let modified: Date
        #endif
        init?(_ url: URL, ceiling: Int) {
            #if canImport(Darwin)
            // Files.app may replace or edit a voice while preserving mtime.
            // Observe the status change clock too, without reading audio on a hit.
            var info = stat()
            guard url.isFileURL, url.withUnsafeFileSystemRepresentation({ path in
                guard let path else { return false }
                return lstat(path,&info) == 0
            }), info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
               let bytes = Int(exactly:info.st_size), bytes > 0, bytes <= ceiling else { return nil }
            self.url = url
            size = bytes
            device = Int64(info.st_dev)
            inode = UInt64(info.st_ino)
            writtenSeconds = Int(info.st_mtimespec.tv_sec)
            writtenNanos = Int(info.st_mtimespec.tv_nsec)
            changeSeconds = Int(info.st_ctimespec.tv_sec)
            changeNanos = Int(info.st_ctimespec.tv_nsec)
            #else
            guard url.isFileURL,
                  let attributes = try? FileManager.default.attributesOfItem(atPath:url.path),
                  let length = attributes[.size] as? NSNumber,
                  let date = attributes[.modificationDate] as? Date,
                  length.intValue > 0, length.intValue <= ceiling else { return nil }
            self.url = url
            size = length.intValue
            modified = date
            inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
            #endif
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
    // Bounded by the next ten file reads. Later renders may arrive out of
    // route order, so their arrival time alone cannot determine priority.
    private var upcoming: [URL:Int] = [:]
    private var total = 0
    private var serial: UInt64 = 0
    private var generation: UInt64 = 0
    private var reads = 0
    private var hits = 0
    private var requests = 0
    private var metricSession: UInt64 = 0
    private var lastDuration: Double?
    private var lastMemory: VoiceMemory.Reading?

    var generationMemory: VoiceMemory.Reading? { locked { lastMemory } }
    func recordMemory(_ sample:VoiceMemory.Reading,forSession owner:UInt64) {
        locked { if owner == metricSession { lastMemory=sample } }
    }

    var inferenceMilliseconds: Double? { locked { lastDuration } }
    var currentMetricSession: UInt64 { locked { metricSession } }
    func recordInference(milliseconds: Double, forSession owner: UInt64? = nil) {
        guard milliseconds.isFinite && milliseconds > 0 else { return }
        locked {
            if let owner, owner != metricSession { return }
            lastDuration = milliseconds
        }
    }
    func clearInference() { locked { lastDuration = nil; lastMemory = nil } }
    func clearSessionMetrics() {
        locked {
            metricSession &+= 1
            lastDuration = nil
            lastMemory = nil
            hits = 0
            requests = 0
        }
    }

    /// No percentage before the first actual read. Model loading, failed
    /// inferences and cache lookups never replace the last successful timing.
    var diagnosticText: [String] {
        var fields: [String] = []
        if let percent = hitPercent { fields.append("语音缓存 " + String(percent) + "%") }
        if let ms = inferenceMilliseconds {
            fields.append(ms < 1000 ? String(format: "推理 %.1f ms", ms) : String(format: "推理 %.2f s", ms / 1000))
        }
        return fields
    }

    // Capture the same-session numerator and denominator under one lock.
    // Disk warm-up reads are not playback requests.
    var trialCacheSnapshot:(requests:Int,hits:Int,clips:Int,bytes:Int) {
        locked { (requests,hits,ledger.count,total) }
    }

    var hitPercent: Int? {
        locked { requests > 0 ? Int((Double(hits) * 100 / Double(requests)).rounded()) : nil }
    }

    init(bytes: Int = 6 * 1024 * 1024, clips: Int = SpeechOptions.maximumPreload + 1) {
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
            upcoming.removeAll(keepingCapacity:true)
            if purge {
                ledger.removeAll()
                total = 0
            }
        }
    }

    /// A paused time-pitch node can fail to resume after an audio route
    /// change. Keep only the original compressed take. Recovery never
    /// increments playback cache counters or runs on the render thread.
    func retainedTake(_ source: Version) -> Data? {
        guard source.size <= 2 * 1024 * 1024 else { return nil }
        // An already retained copy of the exact source is still valid when
        // the file has since been replaced in Files.
        if let bytes = locked({ () -> Data? in
            guard let entry = ledger[source.url], entry.version == source else { return nil }
            return entry.data
        }) { return bytes }
        guard source == Version(source.url,ceiling:source.size),
              let file=try? FileHandle(forReadingFrom:source.url) else { return nil }
        defer { try? file.close() }
        guard let data=try? file.read(upToCount:source.size), data.count == source.size,
              source == Version(source.url,ceiling:source.size) else { return nil }
        return data
    }

    /// Call on the player control queue. A miss falls through to ordinary
    /// file playback immediately, even when the worker is opening this file.
    func take(_ key: URL) -> Data? {
        let (lookup, session) = locked { () -> (Version?, UInt64) in
            requests += 1
            return (ledger[key]?.version, metricSession)
        }
        guard let prior = lookup else { return nil }
        let fresh = Version(key,ceiling:byteLimit)
        return locked {
            guard var entry = ledger[key], entry.version == prior else { return nil }
            guard prior == fresh else { discard(key); return nil }
            serial &+= 1
            entry.tick = serial
            ledger[key] = entry
            if session == metricSession { hits += 1 }
            return entry.data
        }
    }

    func schedule(_ list: [SpeechCue], paths: MediaPaths,
                  preferred: (@Sendable (SpeechCue, [MediaPaths.VoiceClip]) -> URL?)? = nil) {
        let ticket = locked { () -> UInt64 in
            generation &+= 1
            upcoming.removeAll(keepingCapacity:true)
            return generation
        }
        guard !list.isEmpty else { return }
        worker.async { [weak self] in
            guard let self else { return }
            for cue in list.prefix(min(self.itemLimit,SpeechOptions.maximumPreload)) {
                guard self.locked({ self.generation == ticket }) else { return }
                let choices = cue.clips(in:paths)
                // Generated takes are already in the bounded file cache. Only
                // authored recordings belong in this tiny prefetch window.
                guard preferred?(cue, choices) == nil, let url = choices.first?.url else { continue }
                self.warm(url, ticket: ticket)
            }
        }
    }

    private func warm(_ key:URL,ticket:UInt64) {
        guard let version = Version(key,ceiling:min(byteLimit,2*1024*1024)) else { return }
        let needed = locked {
            guard generation == ticket else { return false }
            if upcoming[key] == nil { upcoming[key] = upcoming.count }
            guard ledger[key]?.version != version else { return false }
            // Skip a distant speculative read if it would displace an earlier
            // file from this route. A later, smaller take might still fit.
            let rank = upcoming[key] ?? Int.max
            var room = byteLimit
            for (url,order) in upcoming where order < rank {
                room -= ledger[url]?.data.count ?? 0
            }
            return version.size <= room
        }
        guard needed, let data = try? Data(contentsOf:key),
              data.count == version.size, Version(key,ceiling:byteLimit) == version else { return }
        retain(version,data:data,ticket:ticket,diskRead:true)
    }

    /// Count the file lookup, never the subsequent delivery of a new
    /// prediction for that ticket. Do not retain any of its audio here.
    func recordRenderLookup(hit:Bool, forSession session:UInt64) {
        locked {
            guard session == metricSession else { return }
            requests += 1
            if hit { hits += 1 }
        }
    }

    private func retain(_ version:Version,data:Data,ticket:UInt64,diskRead:Bool) {
        let key = version.url
        locked {
            guard generation == ticket else { return }
            discard(key)
            while total + data.count > byteLimit || ledger.count >= itemLimit {
                guard let oldest = ledger.min(by: { lhs,rhs in
                    let a = upcoming[lhs.key] ?? Int.max
                    let b = upcoming[rhs.key] ?? Int.max
                    return a == b ? lhs.value.tick < rhs.value.tick : a > b
                })?.key else { return }
                discard(oldest)
            }
            serial &+= 1
            ledger[key] = Entry(version:version,data:data,tick:serial)
            total += data.count
            if diskRead { reads += 1 }
        }
    }
    #if !os(iOS)
    /// For deterministic command-line checks only.
    func waitForScheduledReads() { worker.sync {} }
    #endif
}

