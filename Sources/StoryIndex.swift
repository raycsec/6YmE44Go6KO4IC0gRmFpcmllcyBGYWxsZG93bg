import Foundation

/// Immutable lookup tables. Script order and reading order are intentionally independent.
final class StoryIndex: Sendable {
    let rewindPositions:[String:Int]
    let story: Story
    let positions: [String: Address]
    private let readPeers: [String:[String]]
    let sceneNumbers: [String: Int]
    let speakers: [String]
    let samples: [String: String]
    let chineseSamples: [String: String]
    let designedJapaneseSamples: [String: String]
    let designedJapaneseCount: Int
    let chineseClips: Set<String>
    let narration: NarrationCatalog
    let roles: RoleSpeechIndex
    let recordedNarrationCount: Int
    let recordedJapaneseNarrationCount: Int
    let designedVoiceCount: Int
    let supplementalVoiceCount: Int
    var chineseRecordingCount: Int {
        chineseClips.count + recordedNarrationCount + designedVoiceCount + supplementalVoiceCount
    }
    let japaneseNarrationSample: String?
    let sourceCount: Int
    let availableCount: Int
    let sections: [String]
    let hasJapanese: Bool
    let hasLocalizedChoices: Bool
    private let promptMenus: [String:[Choice]]
    let speechKeys: Set<String>
    let program: [Instruction]
    let presetNames: [String]
    let channelSamples: [ListeningClip]
    let referenceClips: [String:ListeningClip]
    /// Source order, without duplicating the catalog on each playback update.
    let listeningRows: [ListeningClip.Kind:[Int]]
    let firstPC: Int
    let additionalPC: Int?
    let entries: [String: Int]
    let initialPC: [String: Int]
    let stopPC: [Int: Int]
    let recalls: [String:RecallProgram]
    let recallGroups: [String]
    let recallLedger: RecallLedger?
    let hasInterludes: Bool
    let readerFeatures: ReaderFeatures

    let voiceSources:MediaPaths.VoiceSources?

    init(story: Story, chineseClips: Set<String> = [], japaneseNarrationClips: Set<String> = [],
         voiceSources:MediaPaths.VoiceSources? = nil,
         supplements:[String:NarrationCatalog.Supplement] = [:]) throws {
        self.voiceSources=voiceSources
        guard story.stageSize.valid, story.performance?.valid != false else { throw ReaderError.invalidCanvas }
        if let indicator = story.performance?.indicator {
            guard let sprites = story.theme?.sprites,
                  indicator.sprites.allSatisfy({ sprites[$0].map(MediaPaths.validGraphic) == true })
            else { throw ReaderError.invalidCanvas }
        }
        if let theme = story.theme {
            let shared = Set((story.toggles ?? []).map(\.flag))
            let extra = Set((theme.galleryToggles ?? []).map(\.flag))
            let replayFlags = theme.recallGalleryFlags ?? []
            guard Set(replayFlags).count==replayFlags.count, replayFlags.allSatisfy(extra.contains),
                  theme.staffMenu?.valid(sprites:theme.sprites ?? [:], tracks:theme.tracks ?? []) != false,
                  theme.controls?.valid(in:theme) != false else { throw ReaderError.invalidCanvas }
            let stored = story.documentSwitches
            let galleryBases = Set((theme.pictures ?? []).compactMap(\.bg))
            let backgrounds = Set(theme.backdrops ?? [])
            let layerPaths = Set(theme.sourceLayers ?? [])
            let cards = theme.archiveCards ?? []
            func validPicker(_ map: [String:String]?, for group: Set<String>) -> Bool {
                guard let map else { return true }
                return map.count <= group.count && map.allSatisfy {
                    group.contains($0.key) && MediaPaths.validGraphic($0.value)
                }
            }
            guard validPicker(theme.pictureIndex, for:galleryBases),
                  validPicker(theme.backdropIndex, for:backgrounds),
                  validPicker(theme.sourceLayerIndex, for:layerPaths),
                  validPicker(theme.sourceLayerOriginals, for:layerPaths),
                  (theme.sourceLayerOriginals ?? [:]).allSatisfy({ $0.key != $0.value }),
                  cards.count <= 4096, cards.allSatisfy(\.valid),
                  Set(cards.map(\.path)).count == cards.count,
                  ArchiveComposition.valid(theme.archiveCompositions ?? [], cards:cards),
                  (theme.cast ?? []).allSatisfy(\.valid),
                  theme.portraitAtlas?.valid(in:theme) != false
            else { throw ReaderError.invalidCanvas }
            let library = theme.listening ?? []
            guard library.count <= 32768, library.allSatisfy(\.valid),
                  Set(library.map(\.key)).count == library.count else { throw ReaderError.invalidCanvas }
            let launchKeys = Set(library.filter { $0.kind == .startup }.map(\.key))
            if let click = theme.titleEffect {
                guard theme.thirdInterface, library.contains(where: {
                    $0.key == click && $0.kind == .effect && $0.librarySource == .effect &&
                    (1...500).contains($0.ms)
                }) else { throw ReaderError.invalidCanvas }
            }
            if let timing = theme.launchTiming {
                guard timing.valid, theme.launchVoices?.isEmpty == false,
                      timing.holdsMS.indices.allSatisfy({ theme.sprites?["splash\($0+1)"] != nil }) else {
                    throw ReaderError.invalidCanvas
                }
            }
            guard (theme.launchVoices.map { (1...1024).contains($0.count) && $0.allSatisfy(launchKeys.contains) } ?? true),
                  theme.voicePreview.map(launchKeys.contains) != false else { throw ReaderError.invalidCanvas }
            guard (0...1000).contains(theme.recallDelayMS ?? 0),
                  stored.count <= 256, Set(stored.map(\.flag)).count == stored.count,
                  stored.allSatisfy({ $0.label.clean != nil && $0.label.count <= 96 }),
                  (theme.sharedGalleryFlags ?? []).allSatisfy(shared.contains),
                  (theme.sourceLayers?.count ?? 0) <= 32768,
                  (theme.sourceLayers ?? []).allSatisfy(MediaPaths.validGraphic),
                  theme.cover?.valid != false, theme.intro?.valid != false, theme.mix?.valid != false,
                  (theme.guide?.count ?? 0) <= 64, SettingsHint.valid(theme.settingsHelp),
                  PictureText.valid(theme.pictureText,sprites:theme.resolvedSprites),
                  PictureNote.valid(theme.pictureNotes,theme:theme),
                  (theme.creditPages?.count ?? 0) <= 256,
                  (theme.creditPages ?? []).allSatisfy({ theme.sprites?[$0] != nil }),
                  (theme.backdropLabels == nil || theme.backdropLabels?.count == theme.backdrops?.count),
                  (0...0.5).contains(theme.standingShift ?? 0.25),
                  (theme.choicePrompts?.count ?? 0) <= 128,
                  (theme.choicePrompts ?? [:]).values.allSatisfy({ $0.count == 3 && $0.allSatisfy { $0.clean != nil } }),
                  (theme.pictures?.count ?? 0) <= 32768,
                  (theme.pictures ?? []).allSatisfy(\.valid),
                  (theme.cast?.count ?? 0) <= 512,
                  (theme.cast ?? []).allSatisfy({ !$0.poses.isEmpty && $0.poses.count <= 512 && $0.faces.count <= 512 })
            else { throw ReaderError.invalidCanvas }
        }
        guard Story.validID(story.projectID) else { throw ReaderError.invalidID }
        guard let first = story.scenes.first else { throw ReaderError.empty }
        var addresses: [String: Address] = [:]
        addresses.reserveCapacity(story.scenes.reduce(0) { $0 + ($1.included ? $1.lines.count : 0) })
        var sceneIDs: [String: Int] = [:]
        sceneIDs.reserveCapacity(story.scenes.count)
        var names = Set<String>()
        var samples: [String: String] = [:]
        var identities: [Int:Set<String>] = [:]
        var chineseSamples: [String: String] = [:]
        var independentSamples: [String: String] = [:]
        var japaneseRoles: [String: String] = [:]
        var liveExamples: [String:String] = [:]
        var japaneseRoleCount = 0
        var spoken = Set<String>()
        let narration = NarrationCatalog(project:story.projectID, keys:chineseClips,
                                         japaneseClips:japaneseNarrationClips, supplements:supplements)
        var roles = RoleSpeechIndex(project:story.projectID,recordings:chineseClips,
                                    japanese:japaneseNarrationClips,castTable:voiceSources?.castTable)
        var narrated = 0, voicedJapanese = 0, designed = 0
        var recordedJapanese: String?
        var firstNarration: String?
        var firstJapaneseNarration: String?
        var firstRecorded: String?
        var japanese = 0
        var available = 0
        var hasAnimation = story.performance?.movies?.isEmpty == false
        var transitionSources = Set<String>()
        for (si, scene) in story.scenes.enumerated() {
            guard sceneIDs.updateValue(si, forKey: scene.id) == nil else {
                throw ReaderError.duplicate(scene.id)
            }
            if !scene.included { continue }
            available += 1
            for (forReplay,entry) in [(false,scene.closing),(true,scene.recallClosing)] {
                guard let closing=entry else { continue }
                let localIDs = Set(scene.lines.map(\.id))
                guard !closing.isEmpty, closing.count <= localIDs.count,
                      closing.allSatisfy({ id,cue in
                          localIDs.contains(id) && cue.valid &&
                          (cue.kind == .blackout || (forReplay && cue.kind == .hold)) &&
                          cue.from == nil && cue.flag == nil && cue.catalog == nil && cue.direct == nil &&
                          cue.bridge == nil && cue.useTarget == nil && (forReplay || cue.stopScoreMS == nil)
                      })
                else { throw ReaderError.line(scene.id) }
            }
            for (row, line) in scene.lines.enumerated() {
                if line.rubyJa?.isEmpty == false, line.ruby(in:.ja) == nil {
                    throw ReaderError.line(line.id)
                }
                if let sounds = line.stageSounds {
                    guard line.waitBefore == nil, StageSoundRoute.valid(sounds,bgm:line.bgm,se:line.se)
                    else { throw ReaderError.line(line.id) }
                    for route in sounds { transitionSources.formUnion(route.from) }
                }
                if let cues = line.transitions {
                    guard (1...32).contains(cues.count), cues.allSatisfy({ $0.valid && $0.stopScoreMS == nil }),
                          cues.reduce(0, { $0 + $1.duration }) <= 60000 else { throw ReaderError.line(line.id) }
                    for cue in cues { if let from = cue.from { transitionSources.formUnion(from) } }
                }
                guard line.insert?.valid != false,
                      (0...0xFFFFFF).contains(line.screenColor ?? 0),
                      (0...0xFFFFFF).contains(line.variant?.screenColor ?? 0) else { throw ReaderError.invalidCanvas }
                if line.insert?.animation == true { hasAnimation = true }
                for layers in [line.layers, line.variant?.layers] {
                    if let layers {
                        guard layers.count <= 100, layers.allSatisfy(\.valid) else { throw ReaderError.invalidCanvas }
                    }
                }
                let addr = Address(scene: si, row: row)
                guard addresses.updateValue(addr, forKey: line.id) == nil else {
                    throw ReaderError.duplicate(line.id)
                }
                if let channel = line.voiceChannel, !(0...255).contains(channel) {
                    throw ReaderError.line(line.id)
                }
                if let voice = line.voice?.clean {
                    roles.observe(line)
                    spoken.insert(voice)
                    let identity = line.audioIdentity
                    if !identity.isEmpty {
                        names.insert(identity)
                        if let channel = line.voiceChannel, channel > 0 {
                            identities[channel, default: []].insert(identity)
                        }
                        if samples[identity] == nil { samples[identity] = line.id }
                        if chineseSamples[identity] == nil, chineseClips.contains(voice) {
                            chineseSamples[identity] = line.id
                        }
                    }
                } else if let take=roles.designed(for:line,project:story.projectID,language:.zh) {
                    roles.observeDesign(line,take:take)
                    if liveExamples[line.audioIdentity]==nil, let text=line.ja?.clean,
                       NarrationPhrasing.japanese(text) != nil { liveExamples[line.audioIdentity]=line.id }
                    let identity = line.audioIdentity
                    names.insert(identity)
                    if independentSamples[identity] == nil { independentSamples[identity] = line.id }
                    designed += 1
                } else if let cue = narration.binding(for:line) {
                    if firstNarration == nil { firstNarration = line.id }
                    if cue.recorded {
                        narrated += 1
                        if firstRecorded == nil { firstRecorded = line.id }
                    }
                }
                if line.ja?.clean != nil {
                    japanese += 1
                    if line.voice == nil, roles.designed(for:line, project:story.projectID, language:.ja) != nil {
                        let identity = line.audioIdentity
                        names.insert(identity)
                        if japaneseRoles[identity] == nil { japaneseRoles[identity] = line.id }
                        japaneseRoleCount += 1
                    }
                    if (firstJapaneseNarration == nil || !japaneseNarrationClips.isEmpty),
                       narration.supportsJapanese, line.voice == nil,
                       let binding=narration.binding(for:line, language:.ja) {
                        if firstJapaneseNarration == nil { firstJapaneseNarration = line.id }
                        if binding.recorded {
                            voicedJapanese += 1
                            if recordedJapanese == nil { recordedJapanese = line.id }
                        }
                    }
                }
            }
        }
        guard !addresses.isEmpty else { throw ReaderError.empty }
        readerFeatures = (story.theme?.readerFeatures ?? ReaderFeatures())
            .resolved(for: story, hasAnimation: hasAnimation)
        if let bad = transitionSources.first(where:{ addresses[$0] == nil }) { throw ReaderError.line(bad) }
        var byChannel = [Int:ListeningClip]()
        var byRole = [String:ListeningClip]()
        var rows = [ListeningClip.Kind:[Int]]()
        for (offset,clip) in (story.theme?.listening ?? []).enumerated() {
            rows[clip.kind,default:[]].append(offset)
            guard let channel = clip.sampleChannel else { continue }
            guard byChannel.updateValue(clip, forKey:channel) == nil else { throw ReaderError.invalidCanvas }
            if let label = clip.progressLabel {
                let key = "reference-gain-\(channel)"
                guard clip.valid, let theme = story.theme,
                      theme.controls?.unlocks?.contains(where: { $0.flag == label.flag }) == true,
                      theme.settingsHelp?.contains(where: {
                          $0.key == key && $0.title == clip.title && $0.section == 0
                      }) == true,
                      ["hintText_", "hintControl_", "hintTextAlt_", "hintControlAlt_", "hintPlateAlt_"]
                          .allSatisfy({ theme.sprites?[$0 + key].map(MediaPaths.validGraphic) == true })
                else { throw ReaderError.invalidCanvas }
            }
            if channel > 0 {
                guard identities[channel] == Set([clip.title]),
                      byRole.updateValue(clip, forKey:clip.title) == nil else { throw ReaderError.invalidCanvas }
            }
        }
        listeningRows = rows
        referenceClips = byRole
        channelSamples = byChannel.keys.sorted().compactMap { byChannel[$0] }

        let flow = story.flow
        var code = flow?.code ?? []
        // Appending standalone chapters must not make a broken script address valid.
        let scripted = code.indices
        if flow != nil && scripted.isEmpty { throw ReaderError.script(0, .truncated) }
        var jumps = flow?.entries ?? [:]
        var appendChapters: [SceneBook] = []
        var tail = code.count
        // Stand-alone chapters remain readable even if the main route never visits them.
        for scene in story.scenes where scene.included && jumps[scene.id] == nil {
            jumps[scene.id] = tail
            tail += scene.lines.count + 1
            appendChapters.append(scene)
        }
        for scene in appendChapters {
            for line in scene.lines { code.append(.dialogue(line.id)) }
            if let choices = scene.choices, !choices.isEmpty {
                let converted = try choices.map { choice -> Choice in
                    guard let target = jumps[choice.target] else { throw ReaderError.target(choice.target) }
                    return Choice(label: choice.label, target: target, labelJa:choice.labelJa)
                }
                code.append(.menu(converted, preset: nil, stop: nil))
            } else if let next = scene.next?.clean {
                guard let pc = jumps[next] else { throw ReaderError.target(next) }
                code.append(Instruction(target: pc))
            } else {
                code.append(.finish(nil))
            }
        }

        guard let entry = flow?.start ?? jumps[story.start ?? first.id] else {
            throw ReaderError.target(story.start ?? first.id)
        }
        let valid = code.indices
        let entryRange = flow == nil ? valid : scripted
        guard entryRange.contains(entry) else { throw ReaderError.target(String(entry)) }
        if let pc = flow?.additional, !scripted.contains(pc) { throw ReaderError.target(String(pc)) }
        for (id, pc) in flow?.entries ?? jumps where !entryRange.contains(pc) { throw ReaderError.target(id) }
        var linePCs: [String: Int] = [:]
        linePCs.reserveCapacity(addresses.count)
        var stopPCs: [Int: Int] = [:]
        for (pc, op) in code.enumerated() {
            if let key = op.stopKey {
                guard key >= 0, stopPCs.updateValue(pc, forKey: key) == nil else {
                    throw ReaderError.script(pc, .anchor)
                }
            }
            switch op {
            case .dialogue(let id):
                guard addresses[id] != nil else { throw ReaderError.line(id) }
                if linePCs[id] == nil { linePCs[id] = pc }
            case .menu(let options, let preset, _):
                guard (1...64).contains(options.count),
                      options.allSatisfy({ $0.label.clean != nil && ($0.labelJa?.utf8.count ?? 0) <= 512 }) else {
                    throw ReaderError.script(pc, .menu)
                }
                if let preset, options.count != 2 || preset.clean == nil || preset.utf8.count > 64 {
                    throw ReaderError.script(pc, .menu)
                }
                let destinations = scripted.contains(pc) ? scripted : valid
                guard options.allSatisfy({ destinations.contains($0.target) }) else {
                    throw ReaderError.script(pc, .destination)
                }
            case .jump(let target, _):
                let destinations = scripted.contains(pc) ? scripted : valid
                guard destinations.contains(target) else { throw ReaderError.script(pc, .destination) }
            case .assign(let flag, let value):
                guard flag != story.performance?.insertBaseFlag,
                      story.performance?.accepts(flag, value: value) != false else {
                    throw ReaderError.script(pc, .flag)
                }
            case .increment(let flag, _):
                guard flag != story.performance?.insertBaseFlag else { throw ReaderError.script(pc, .flag) }
            case .finish, .blocked:
                break
            }
        }
        let migration = flow?.legacyMenus ?? []
        guard migration.count <= 128 else { throw ReaderError.operation(code.count) }
        // Neither generated chapters nor saved-menu stubs are a continuation.
        if !appendChapters.isEmpty || !migration.isEmpty,
           let last = flow?.code.last, last.fallsThrough {
            throw ReaderError.script(scripted.upperBound - 1, .truncated)
        }
        for menu in migration {
            guard menu.stopKey >= 0, stopPCs[menu.stopKey] == nil,
                  (1...64).contains(menu.choices.count),
                  menu.choices.allSatisfy({ scripted.contains($0.target) && $0.label.clean != nil &&
                      $0.label.utf8.count <= 512 && ($0.labelJa?.utf8.count ?? 0) <= 512 && $0.tests == nil }) else {
                throw ReaderError.operation(code.count)
            }
            stopPCs[menu.stopKey] = code.count
            code.append(.menu(menu.choices, preset: nil, stop: menu.stopKey))
        }
        let listing = story.theme?.recalls ?? []
        if let run=story.theme?.presentation {
            guard (0...3000).contains(run.fadeMS), (0...120000).contains(run.musicFadeMS ?? 0),
                  (1...32).contains(run.openingMS.count),
                  run.creditsMS.count==story.theme?.creditPages?.count, !run.creditsMS.isEmpty,
                  (run.creditsMS+run.openingMS).allSatisfy({ (1...120000).contains($0) }),
                  run.openingMS.indices.allSatisfy({ story.theme?.sprites?["splash\($0+1)"] != nil }) else {
                throw ReaderError.invalidCanvas
            }
            for (source,targets) in run.creditEdges {
                guard addresses[source] != nil, !targets.isEmpty, targets.allSatisfy({ addresses[$0] != nil })
                else { throw ReaderError.operation(0) }
            }
            for (source,targets) in run.creditEndKeys {
                guard addresses[source] != nil, !targets.isEmpty,
                      targets.allSatisfy({ key in stopPCs[key].map { code[$0].end == true } == true })
                else { throw ReaderError.operation(0) }
            }
        }
        for (id,plan) in story.theme?.insertPlans ?? [:] {
            guard let point=addresses[id] else { throw ReaderError.line(id) }
            let line=story.scenes[point.scene].lines[point.row]
            guard let sequence=line.insert, plan.valid(for:sequence), line.waitBefore == nil else {
                throw ReaderError.line(id)
            }
            if let prior=plan.previousID {
                guard prior != id, addresses[prior] != nil else { throw ReaderError.line(id) }
            }
        }
        if let marks = story.theme?.controls?.pictureMarks {
            for id in marks.keys where addresses[id] == nil { throw ReaderError.line(id) }
        }
        if let registry=story.theme?.controls?.pictureRegister {
            guard registry.valid(in:code) else { throw ReaderError.operation(0) }
        }
        for rule in story.theme?.controls?.unlocks ?? [] {
            if let ends=rule.stopKeys {
                guard ends.allSatisfy({ key in stopPCs[key].map { code[$0].end == true } == true })
                else { throw ReaderError.operation(0) }
            } else if rule.from.flatMap({ addresses[$0] })==nil || rule.to.flatMap({ addresses[$0] })==nil {
                throw ReaderError.operation(0)
            }
        }
        guard listing.count <= 4096 else { throw ReaderError.operation(0) }
        let reserved = Set(story.documentSwitches.map(\.flag))
        var compiled = [String:RecallProgram]()
        var groups = [String]()
        var groupSet = Set<String>()
        var ends = [String:Int]()
        var beginnings = [String:Int]()
        var previousScene: String?
        var split = Set<String>()
        if !listing.isEmpty || story.scenes.contains(where: { $0.routes?.isEmpty == false }) {
            for (pc,op) in code.enumerated() {
                guard let id=op.line, let address=addresses[id] else { continue }
                let section=story.scenes[address.scene].id
                if section != previousScene && ends[section] != nil { split.insert(section) }
                if beginnings[section] == nil { beginnings[section] = pc }
                ends[section] = pc
                previousScene = section
            }
        }
        if let limits = flow?.limits {
            guard Set(limits.keys) == Set(ends.keys), Set(limits.keys) == Set(jumps.keys) else {
                throw ReaderError.operation(0)
            }
            let sorted = jumps.sorted { $0.value < $1.value }
            for (i,item) in sorted.enumerated() {
                let next = i + 1 < sorted.count ? sorted[i+1].value : code.count
                guard let boundary = limits[item.key], let last = ends[item.key],
                      last <= boundary, boundary < next else { throw ReaderError.target(item.key) }
            }
            ends = limits
        }
        func chapterRange(_ section: String) throws -> ClosedRange<Int> {
            guard let start=jumps[section], let first=beginnings[section], let end=ends[section],
                  start<=first, first<=end, !split.contains(section),
                  !code[start..<first].contains(where:{ $0.line != nil }) else { throw ReaderError.target(section) }
            return start...end
        }
        for route in listing {
            guard Story.validID(route.id), compiled[route.id] == nil,
                  route.group.clean != nil, route.group.count <= 64, (1...4096).contains(route.number),
                  (1...16).contains(route.chapters.count), route.flags.count <= 64,
                  route.flags.allSatisfy({ (0...999_999_999).contains($0.key) && !reserved.contains($0.key)
                      && (-1_000_000...1_000_000).contains($0.value) }) else { throw ReaderError.operation(0) }
            let ranges = try route.chapters.map(chapterRange)
            compiled[route.id] = RecallProgram(item:route,ranges:ranges)
            if groupSet.insert(route.group).inserted { groups.append(route.group) }
        }
        var pageIDs = Set<String>()
        for scene in story.scenes {
            var previous = 0
            for page in scene.originalPages ?? [] {
                guard Story.validID(page.id), addresses[page.id] == nil,
                      pageIDs.insert(page.id).inserted, page.position > previous,
                      page.position <= 10_000_000, page.zh.clean != nil, page.zh.utf8.count <= 65_536,
                      page.name.map({ $0.clean != nil && $0.utf8.count <= 512 }) ?? true
                else { throw ReaderError.line(page.id) }
                previous = page.position
            }
            guard let routes = scene.routes, !routes.isEmpty else { continue }
            guard scene.included, routes.count <= 4096, compiled.count + routes.count <= 65_536 else {
                throw ReaderError.target(scene.id)
            }
            let head = try chapterRange(scene.id)
            // A final transfer after the last dialogue returns to the caller.
            // Include only this transfer, never a following chapter's content.
            func throughReturn(_ upper: Int) -> Int {
                if flow?.limits != nil { return upper }
                let next = upper + 1
                if code.indices.contains(next), code[next].target != nil,
                   code[next].tests == nil { return next }
                return upper
            }
            for (offset, route) in routes.enumerated() {
                var lower = head.lowerBound
                if let anchor = route.entryLine {
                    guard let pc = linePCs[anchor], head.contains(pc), code[pc].line == anchor else {
                        throw ReaderError.target(route.id)
                    }
                    lower = pc
                }
                let children = route.children ?? []
                guard children.count <= 15 else { throw ReaderError.target(route.id) }
                var upper = head.upperBound
                var capacity = scene.lines.count
                for child in children {
                    let part = try chapterRange(child)
                    guard let row = sceneIDs[child], story.scenes[row].included,
                          part.lowerBound == throughReturn(upper) + 1 else {
                        throw ReaderError.target(route.id)
                    }
                    capacity += story.scenes[row].lines.count
                    upper = part.upperBound
                }
                if !children.isEmpty { upper = throughReturn(upper) }
                let range = lower...upper
                guard Story.validID(route.id), route.id.hasPrefix("catalog-"), compiled[route.id] == nil,
                      route.title.clean != nil, route.title.utf8.count <= 1024, route.detail.utf8.count <= 8192,
                      (route.titleJa?.utf8.count ?? 0) <= 1024, (route.detailJa?.utf8.count ?? 0) <= 8192,
                      route.count > 0, route.count <= capacity,
                      route.nextScene.map({ jumps[$0] != nil && sceneIDs[$0] != nil }) ?? true,
                      route.flags.count <= 64, route.flags.allSatisfy({
                          (-999_999_999...999_999_999).contains($0.key) && !(9991...9993).contains($0.key)
                              && (-1_000_000...1_000_000).contains($0.value)
                      }),
                      route.choices.count <= 128, route.choices.allSatisfy({ key, selected in
                          guard let pc = stopPCs[key], range.contains(pc), let options = code[pc].choices else { return false }
                          return options.indices.contains(selected)
                      }) else { throw ReaderError.target(route.id) }
                let item = RecallItem(id:route.id, group:scene.id, number:offset+1, chapters:[scene.id], flags:route.flags)
                compiled[route.id] = RecallProgram(item:item, ranges:[range], route:route)
            }
        }
        recalls = compiled
        recallGroups = groups
        if let mode=story.theme?.controls?.recallModeFlag {
            guard !reserved.contains(mode) else { throw ReaderError.operation(0) }
            recallLedger=try RecallLedger(mode:mode,items:listing,positions:jumps,code:code)
        } else { recallLedger=nil }
        self.story = story
        positions = addresses
        readPeers = try Self.buildReadPeers(story, positions:addresses)
        sceneNumbers = sceneIDs
        self.narration = narration
        self.roles = roles
        recordedNarrationCount = narrated
        recordedJapaneseNarrationCount = voicedJapanese
        designedVoiceCount = designed
        // Observe every original first. A role credit without an original
        // recording must not displace a later authored Japanese preview.
        // Originals and finished examples are ranked ahead of generative
        // previews. Never increase the recorded count for a model permit.
        for (actor,id) in liveExamples where japaneseRoles[actor]==nil {
            guard let address=addresses[id] else { continue }
            let item=story.scenes[address.scene].lines[address.row]
            guard roles.binding(for:item,project:story.projectID,language:.ja) != nil else { continue }
            japaneseRoles[actor]=id
        }
        designedJapaneseSamples = japaneseRoles
        designedJapaneseCount = japaneseRoleCount
        samples.merge(japaneseRoles) { original, _ in original }
        samples.merge(independentSamples) { original, _ in original }
        chineseSamples.merge(independentSamples) { paired, _ in paired }
        // Only inspect the few supplemental recording keys. Use the complete
        // cast, not a partial index at the position of a silent line.
        var supplemental = 0
        let extraPrefix = "dub1.zh."
        for key in chineseClips.filter({ $0.hasPrefix(extraPrefix) }).sorted() {
            let rest = key.dropFirst(extraPrefix.count)
            guard let separator = rest.lastIndex(of:"."),
                  let point = addresses[String(rest[..<separator])] else { continue }
            let line = story.scenes[point.scene].lines[point.row]
            guard roles.designed(for:line, project:story.projectID, language:.zh) == nil,
                  let cast = roles.binding(for:line, project:story.projectID, language:.zh),
                  cast.permit.take == key, !spoken.contains(key) else { continue }
            supplemental += 1
            let identity = cast.permit.actor
            if chineseSamples[identity] == nil { chineseSamples[identity] = line.id }
        }
        supplementalVoiceCount = supplemental
        japaneseNarrationSample = recordedJapanese ?? firstJapaneseNarration
        if let sample = firstRecorded ?? firstNarration ?? firstJapaneseNarration {
            names.insert(NarrationCatalog.actor)
            samples[NarrationCatalog.actor] = sample
            chineseSamples[NarrationCatalog.actor] = firstRecorded
        }
        speakers = names.sorted()
        self.samples = samples
        self.chineseSamples = chineseSamples
        self.chineseClips = chineseClips.intersection(spoken)
        sourceCount = japanese
        availableCount = available
        var labels: [String] = []
        for scene in story.scenes where scene.included {
            if let name = scene.section?.clean, !labels.contains(name), labels.count < 12 { labels.append(name) }
        }
        sections=labels
        let translated = code.contains { operation in
            operation.choices?.contains { $0.labelJa?.clean != nil } == true
        }
        hasLocalizedChoices = translated
        hasJapanese = japanese > 0 || translated || compiled.values.contains { program in
            program.route?.titleJa?.clean != nil || program.route?.detailJa?.clean != nil
        }
        speechKeys = spoken
        firstPC = entry
        additionalPC = flow?.additional
        initialPC = linePCs
        stopPC = stopPCs
        hasInterludes = story.scenes.contains { $0.included && $0.interlude == true }
        presetNames = Set(code.compactMap(\.preset)).sorted()
        // A shared preset may appear in several menus. Reuse a translated
        // pair only when the declared pair and every use agree exactly.
        var localized = [String:[Choice]]()
        if translated, let prompts = story.theme?.choicePrompts {
            var ambiguous = Set<String>()
            for op in code {
                guard let key = op.preset, let prompt = prompts[key] else { continue }
                guard let pair = op.choices, pair.count == 2,
                      pair.map(\.label) == Array(prompt.dropFirst()),
                      pair.contains(where:{ $0.labelJa?.clean != nil }),
                      localized[key].map({ $0.map(\.labelJa) == pair.map(\.labelJa) }) != false
                else { ambiguous.insert(key); continue }
                localized[key] = pair
            }
            for key in ambiguous { localized.removeValue(forKey:key) }
        }
        promptMenus = localized
        program = code
        entries = jumps
        if let nav=story.theme?.navigation {
            guard nav.valid(code,entries:jumps) else { throw ReaderError.operation(0) }
            rewindPositions=Dictionary(uniqueKeysWithValues:nav.rewind.map { ($0.value,$0.key) })
        } else { rewindPositions=[:] }
    }


    func translatedPrompt(_ key: String, offset: Int, in language: SubtitleLanguage) -> String? {
        guard let options = promptMenus[key], options.indices.contains(offset) else { return nil }
        return options[offset].label(in:language)
    }

    private static func buildReadPeers(_ story: Story, positions: [String:Address]) throws -> [String:[String]] {
        guard let groups = story.sharedReadGroups, !groups.isEmpty else { return [:] }
        guard groups.count <= positions.count / 2 else { throw ReaderError.line("sharedReadGroups") }
        var claimed = Set<String>()
        var result = [String:[String]]()
        for group in groups {
            guard (2...32).contains(group.count) else { throw ReaderError.line("sharedReadGroups") }
            var first: Dialogue?
            var matches = true
            for id in group {
                guard let point = positions[id], claimed.insert(id).inserted else { throw ReaderError.line(id) }
                let row = story.scenes[point.scene].lines[point.row]
                if let first { matches = matches && first.matchesReadPage(row) }
                else { first = row }
            }
            // A per-installation edit invalidates only this equivalence, never
            // the book, and does not grant visits to the other positions.
            if matches { for id in group { result[id] = group } }
        }
        return result
    }

    func previouslyRead(_ id: String, visited: Set<String>) -> Bool {
        visited.contains(id) || readPeers[id]?.contains(where:visited.contains) == true
    }

    func line(_ id: String?) -> Dialogue? {
        guard let id, let address = positions[id] else { return nil }
        var line = story.scenes[address.scene].lines[address.row]
        line.stageTable = story.performance
        return line
    }

    /// Channel titles are persistent mixer identities. Show the translated
    /// name only for a channel with a verified one-to-one voice sample.
    func voiceLabel(_ identity: String, in language: SubtitleLanguage) -> String {
        if identity == NarrationCatalog.actor {
            return japaneseNarrationSample == nil ? language.ui("中文旁白", "中国語ナレーション") : language.ui("旁白", "ナレーション")
        }
        guard story.theme?.mix?.independentChannels == true,
              let channel = referenceClips[identity]?.sampleChannel, channel > 0,
              let sample = line(samples[identity]), sample.voiceChannel == channel,
              sample.audioIdentity == identity else { return identity }
        return sample.speaker(in:language).clean ?? identity
    }

    func speechIdentity(for line: Dialogue) -> String {
        if line.voice != nil { return line.audioIdentity }
        return roles.actor(for:line) ?? narration.identity(for:line)
    }

    /// Resolve raw script keys identically for a direct replay and a detached
    /// history walk. Only a same-line recording or a verified, available
    /// same-role input can make a missing original playable.
    func canReplayOriginal(_ line:Dialogue, language:VoiceLanguage, paths:MediaPaths,
                           generate:Bool, cached:(SpeechCue,MediaPaths)->Bool) -> Bool {
        guard let key=line.voice?.clean else { return false }
        if paths.voiceClip(key,language:language) != nil { return true }
        if language == .zh, !key.hasPrefix("des1."), paths.voiceClip(key,language:.ja) != nil { return true }
        guard let cue=SpeechCue(line:line,project:story.projectID,language:language,roles:roles,paths:paths),
              cue.id == line.id, cue.actor == line.audioIdentity, cue.take == key, cue.permit != nil,
              let reference=cue.roleReference, paths.hasRoleReference(reference) else { return false }
        return generate || cached(cue,paths)
    }

    /// Use the language of an existing narration sample for implicit tuning.
    /// An old per-work Japanese setting must not select an absent inspector row.
    func narrationLanguage(in prefs: Preferences) -> VoiceLanguage {
        let selection = prefs.speechLanguage(for:NarrationCatalog.actor)
        guard selection == .ja, prefs.narrationMode == .follow,
              japaneseNarrationSample == nil, recordedNarrationCount > 0 else { return selection }
        return .zh
    }

    /// Resolve the same line before looking up its files, queueing speech or
    /// showing Replay. No language overrides are written back to preferences.
    func playbackLanguage(for line: Dialogue, actor: String, prefs: Preferences,
                          paths:MediaPaths? = nil, canProvide:(SpeechPermit)->Bool = { _ in true }) -> VoiceLanguage {
        let selection = prefs.speechLanguage(for:actor)
        if selection == .ja, line.voice == nil, actor != NarrationCatalog.actor {
            if let pair=roles.japanesePair(for:line,project:story.projectID) {
                if roles.hasJapanese(pair.target) { return .ja }
                if let role=roles.binding(for:line,project:story.projectID,language:.ja),
                   canProvide(role.permit) { return .ja }
                // A newly installed Japanese take still outranks Mandarin.
                return paths?.voiceClip(pair.target,language:.ja) == nil ? .zh:.ja
            }
            if line.ja?.clean == nil,
               roles.designed(for:line,project:story.projectID,language:.zh) != nil { return .zh }
        }
        guard actor == NarrationCatalog.actor, selection == .ja, line.voice == nil,
              prefs.narrationMode == .follow else { return selection }
        if let japanese = narration.binding(for:line,language:.ja) {
            // The recorded take, an eligible local request or a matching cache
            // all precede an optional same-line recording in another language.
            if japanese.recorded || japanese.permit.map(canProvide) == true ||
                paths?.voiceClip(japanese.take,language:.ja) != nil { return selection }
        }
        guard let chinese=narration.binding(for:line,language:.zh),
              chinese.recorded || paths?.voiceClip(chinese.take,language:.zh) != nil else { return selection }
        return .zh
    }

    func insertPlan(for line:Dialogue) -> InsertPlan? {
        if let fixed=story.theme?.insertPlans?[line.id] { return fixed }
        guard story.performance?.insertBaseFlag != nil, let sequence=line.insert else { return nil }
        return InsertPlan(numbered:sequence.steps.count,tp:false,prefix:0,sourceTimed:true)
    }

    func insertCanvas(_ plan:InsertPlan, for row:Dialogue, flags:[Int:Int]) -> FrameSpec {
        guard plan.sourceTimed == true, let table=story.performance, let key=table.insertBaseFlag,
              let saved=flags[key], saved != flags[table.firstSlot] else {
            return FrameSpec(line(plan.previousID) ?? row,flags:flags)
        }
        var captured=flags
        captured[table.firstSlot]=saved
        return FrameSpec(row,flags:captured)
    }

    func insertFrame(_ id:String?, flags:[Int:Int], position:Int) -> FrameSpec? {
        guard var row=line(id) else { return nil }
        story.performance?.apply(to:&row,flags:flags)
        guard let sequence=row.insert, sequence.steps.indices.contains(position),
              let plan=insertPlan(for:row), plan.valid(for:sequence) else { return nil }
        let base=insertCanvas(plan,for:row,flags:flags)
        return plan.frame(sequence,base:base,flags:flags,step:position,shade:plan.shade(for:position))
    }

    func scene(_ id: String?) -> SceneBook? {
        guard let id, let address = positions[id] else { return nil }
        return story.scenes[address.scene]
    }
}

extension StoryIndex {
    /// Catalogue, backgrounds and read history are separate sets. Grid
    /// navigation never has to walk all of the dialogue on the main thread.
    func album(_ section: Int, read: Set<String>, history: Set<String>,
               settings: [Int:Int], catalogue: [PicturePlate]? = nil,
               sourceGroup: String? = nil) -> [FrameSpec] {
        if section == 3, let sourceGroup {
            let drawings = (story.theme?.archiveCompositions ?? []).compactMap {
                $0.group == sourceGroup ? $0.frame : nil
            }
            if !drawings.isEmpty { return drawings }
            return (story.theme?.archiveCards ?? []).compactMap {
                $0.group == sourceGroup ? FrameSpec(background:$0.path) : nil
            }
        }
        if section == 0 || section == 3 {
            let paths = section == 3 ? story.theme?.sourceLayers : story.theme?.backdrops
            return (paths ?? []).map { FrameSpec(background:$0) }
        }
        var frames: [FrameSpec] = []
        var unique = Set<FrameSpec>()
        func add(_ spec: FrameSpec) {
            if spec.bg == nil && spec.layers.isEmpty { return }
            if unique.insert(spec).inserted { frames.append(spec) }
        }
        if section == 2 {
            // Registered books must be resolved through GalleryPage, which
            // is the sole owner of their per-cell eligibility checks.
            guard story.theme?.controls?.pictureRegister == nil else { return [] }
            for picture in catalogue ?? story.theme?.pictures ?? [] {
                if Task.isCancelled { return [] }
                add(picture.frame(flags:settings))
            }
        } else {
            let marks = FrameHistory(history,index:self)
            for chapter in story.scenes where chapter.included {
                if Task.isCancelled { return [] }
                for source in chapter.lines where read.contains(source.id) {
                    if Task.isCancelled { return [] }
                    for flags in marks.states(for:source.id) {
                        var line=source
                        if let stage=story.performance {
                            line.stageTable=stage
                            if let insert=stage.insertion(flags) { line.insert=insert }
                        }
                        add(FrameSpec(line,flags:flags))
                        if let motion = line.insert {
                            if let plan=insertPlan(for:line) {
                                let base=insertCanvas(plan,for:line,flags:flags)
                                if motion.flag.map({flags[$0,default:0]==1}) ?? true {
                                    for i in motion.steps.indices {
                                        add(plan.frame(motion,base:base,flags:flags,step:i,shade:plan.shade(for:i)))
                                    }
                                }
                            } else {
                                for i in motion.steps.indices { add(FrameSpec(line,flags:flags,step:i)) }
                            }
                        }
                    }
                }
            }
        }
        return frames
    }
}
