import Foundation

private struct CheckError: Error, CustomStringConvertible {
    var description: String
    init(_ message: String) { description = message }
}

private func check(_ test: @autoclosure () throws -> Bool, _ reason: String) throws {
    if try !test() { throw CheckError(reason) }
}

// On non-Apple hosts, exercise the installer's chunking, rollback and path checks
// using a deterministic test digest. The iOS app always uses CryptoKit SHA-256.
#if canImport(CryptoKit)
private typealias TestDigest = SecureDigest
#else
private struct TestDigest: FileDigest {
    var count = 0
    mutating func append(_ chunk: Data) { count += chunk.count }
    mutating func hexDigest() -> String { String(format: "%064lld", Int64(count)) }
}
#endif

@main
enum CheckRunner {
    static func main() throws {
        try testLandscapeTargets()
        let sample = try InterfaceDemo.sample()
        var reader = try ReaderCore(index: sample)
        try check(reader.current?.id == "a.1", "start")
        try check(reader.current?.secondary(in: .both) != nil, "bilingual")
        try reader.advance()
        try reader.advance()
        try reader.advance()
        try check(reader.choices.count == 2, "branch")
        let before = reader.snapshot()
        try reader.advance(choice: 1)
        try check(reader.current?.id == "c.1", "second branch")
        try reader.advance()
        try check(reader.finished, "ending")
        try reader.restore(before)
        try reader.advance(choice: 0)
        try check(reader.current?.id == "b.1", "first branch after loading")
        try reader.rewind(to: 1)
        try check(reader.current?.id == "a.2", "rewind")
        try check(reader.trail.count == 1, "pruned timeline")
        try runProgram()
        try testInstaller(save: before)
        try testMissingChapter()
        try testPitch()
        print("PASS: paths, imports, rollback, voice fallback, saves, subtitles and branching")
        for arg in CommandLine.arguments.dropFirst() {
            let data = try Data(contentsOf: URL(fileURLWithPath: arg), options: .mappedIfSafe)
            let index = try StoryIndex(story: JSONDecoder().decode(Story.self, from: data))
            try exercise(index)
        }
    }

    static func testLandscapeTargets() throws {
        let screens: [(CGFloat,CGFloat)] = [
            (568,320),(667,375),(724,354),(734,372),(762,381),(814,409),
            (960,540),(1024,748),(1133,724),(1194,814),(1366,1004)
        ]
        for (width,height) in screens {
            let view = StageLayout(CGSize(width:width,height:height))
            try check(view.width <= width+0.01 && view.height <= height+0.01, "scene cannot be cropped")
            try check(abs(view.width / view.height - 16.0 / 9.0) < 0.001, "square pixels")
            try check(view.titleButtonWidth >= 44 && view.titleRow >= 44, "title taps")
            let rows = CGFloat(6 / view.titleColumns)
            try check(view.titleY + rows * view.titleRow <= view.height+0.001, "visible last menu item")
            try check(view.dockRow >= 44 && (view.dockWidth-4)/CGFloat(view.dockColumns) >= 44, "dock taps")
            try check(view.dialogueWidth >= view.width * 0.62, "readable type measure")
            try check(view.slotWidth >= 180 && max(55,view.slotHeight) >= 44, "save slots")
        }
        var slots = Set<Int>()
        for page in 0 ..< StageLayout.pages {
            for cell in 0 ..< StageLayout.perPage {
                if let n = StageLayout.slot(page,cell) {
                    try check(slots.insert(n).inserted, "duplicate file slot")
                }
            }
        }
        try check(slots == Set(1 ... 1000), "save page overflow")
        try check(StageLayout.slot(0,-1) == nil && StageLayout.slot(55,10) == nil, "unavailable cells")
    }

    static func testPitch() throws {
        var preferences = Preferences()
        preferences.volume = 0.8
        preferences.setGain(0.5,speaker:"demo")
        preferences.setPitch(-1.31, speaker: "demo", language: .zh)
        preferences.setPitch(9, speaker: "demo", language: .ja)
        let bytes = try JSONEncoder().encode(preferences)
        let copy = try JSONDecoder().decode(Preferences.self, from: bytes)
        try check(copy.effectiveVolume("demo") == 0.4 && copy.effectiveVolume("other") == 0.8, "role gain")
        try check(copy.pitch(for: "demo", language: .ja) == 4, "pitch clamp")
        try check(copy.pitch(for: "demo", language: .zh) == -1.3, "pitch precision")
        try check(copy.pitch(for: "other", language: .zh) == 0, "speaker isolation")
    }

    static func testMissingChapter() throws {
        let source = #"""
        {"id":"test.unavailable", "scenes":[
          {"id":"a","title":"Read","lines":[{"id":"a.1","zh":"A"}]},
          {"id":"b","title":"Unavailable","lines":[],"available":false}],
         "flow":{"entries":{"a":0},"start":0,"code":[{"line":"a.1"},{"unavailable":true}]}}
        """#
        let index = try StoryIndex(story: JSONDecoder().decode(Story.self, from: Data(source.utf8)))
        try check(index.entries["b"] == nil, "missing chapter was selectable")
        var reader = try ReaderCore(index: index)
        try reader.advance()
        try check(reader.finished && !reader.cursor.ended && reader.cursor.unavailable == true, "missing vs ending")
        let snapshot = reader.snapshot()
        try reader.restore(snapshot)
        try check(reader.cursor.unavailable == true, "missing stop roundtrip")
    }

    static func runProgram() throws {
        let source = #"""
        {"scenes":[{"id":"s","title":"Current","lines":[{"id":"a","zh":"甲"},{"id":"b","zh":"乙"},{"id":"c","zh":"丙"}]}],
         "flow":{"entries":{"s":0},"start":0,"additional":7,"code":[
           {"set":4,"value":11},{"line":"a"},{"add":4,"value":1},
           {"target":5,"tests":[{"flag":4,"op":"==","value":12}]},{"target":4},
           {"choices":[{"label":"one","target":6},{"label":"two","target":7,"tests":[{"flag":3,"op":"<","value":0}]}]},
           {"line":"b"},{"line":"c"},{"end":true}
         ]}}
        """#
        let index = try StoryIndex(story: JSONDecoder().decode(Story.self, from: Data(source.utf8)))
        var core = try ReaderCore(index: index)
        try check(core.cursor.flags[4] == 11, "set")
        try core.advance()
        try check(core.cursor.flags[4] == 12 && core.choices.count == 1, "conditional")
        try core.advance(choice: 0)
        try check(core.current?.id == "b", "jump")
        try core.rewind(to: 0)
        try check(core.cursor.flags[4] == 11, "flag rewind")
        try core.start(at: 7)
        try check(core.current?.id == "c", "additional")
        do {
            try core.start(at: 4)
            throw CheckError("unbounded loop accepted")
        } catch ReaderError.loop { }
        try check(core.current?.id == "c", "failed transition mutated prior position")
    }

    static func testInstaller(save: Bookmark) throws {
        let fs = FileManager.default
        let folder = fs.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fs.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fs.removeItem(at: folder) }
        let docs = folder.appendingPathComponent("Docs")
        let bundle = folder.appendingPathComponent("Content")
        let storage = folder.appendingPathComponent("State")
        let paths = MediaPaths(documents: docs, packaged: bundle, storage: storage)
        let package = folder.appendingPathComponent("test.ffpack")
        func writePack(_ pairs: [(String, Data)], mode: String = "patch", broken: Bool = false,
                       project: String? = nil) throws {
            var files: [[String: Any]] = []
            for (name, bytes) in pairs {
                var digest = TestDigest()
                digest.append(bytes)
                let hash = broken ? String(repeating: "0", count: 64) : digest.hexDigest()
                files.append(["path": name, "size": bytes.count, "sha256": hash])
            }
            var manifest: [String: Any] = ["files": files, "mode": mode]
            manifest["project"] = project
            let json = try JSONSerialization.data(withJSONObject: manifest)
            var data = Data("FFPACK01".utf8)
            var length = UInt64(json.count).littleEndian
            withUnsafeBytes(of: &length) { data.append(contentsOf: $0) }
            data.append(json)
            for pair in pairs { data.append(pair.1) }
            try data.write(to: package)
        }
        let title = #"{"id":"test.one","scenes":[{"id":"test","title":"A","lines":[{"id":"t","zh":"ok"}]}]}"#
        let source = Data(title.utf8)
        let payload = Data(repeating: 91, count: 1_400_000)
        try writePack([("story.json", source), ("Voice/ja/test.m4a", payload)], mode: "full")
        let (installed, index) = try PackInstaller<TestDigest>(paths: paths).install(package)
        try check(index.story.scenes.count == 1, "decoded story")
        try check(installed.clips("test", preferred: .zh).first?.language == .ja, "Japanese fallback")
        try check(installed.asset("../story.json") == nil, "directory traversal")
        try check(installed.clips("..\\story", preferred: .ja).isEmpty, "bad stem")
        try writePack([("Voice/zh/test.m4a", payload)])
        let (patched, _) = try PackInstaller<TestDigest>(paths: installed).install(package)
        try check(patched.clips("test", preferred: .zh).map(\.language) == [.zh, .ja], "bilingual track")
        try writePack([("story.json", source)], broken: true)
        do {
            _ = try PackInstaller<TestDigest>(paths: patched).install(package)
            throw CheckError("checksum mismatch accepted")
        } catch ImportFailure.damaged { }
        try writePack([("Art/../../escape.png", Data([0]))])
        do {
            _ = try PackInstaller<TestDigest>(paths: patched).install(package)
            throw CheckError("malicious path accepted")
        } catch ImportFailure.badFile { }
        try writePack([("story.json", source)])
        do {
            _ = try PackInstaller<TestDigest>(paths: patched).install(package, cancelled: { true })
            throw CheckError("cancel ignored")
        } catch ImportFailure.cancelled { }
        let reopened = MediaPaths(documents: docs, packaged: bundle, storage: storage)
        try check(reopened.installed.count == 2, "atomic pointer was damaged")
        try check(try reopened.readStory().positions.count == 1, "reopen")
        try reopened.write(save, to: "slot01")
        try check(reopened.read(Bookmark.self, from: "slot01")?.cursor == save.cursor, "save slot round trip")
        try writePack([("story.json", source)], mode: "full")
        let (fresh, _) = try PackInstaller<TestDigest>(paths: reopened).install(package)
        try check(fresh.installed.count == 1, "replace")
        try check(fresh.clips("test", preferred: .ja).isEmpty, "stale audio")
        let replacement = Data(title.replacingOccurrences(of: "test.one", with: "test.two").utf8)
        try writePack([("story.json", replacement)], mode: "full", project: "test.two")
        let (both, two) = try PackInstaller<TestDigest>(paths: fresh).install(package)
        try check(two.story.projectID == "test.two" && both.catalog.works.count == 2, "project shelf")
        let profileA = both.saveArea(for: "test.one")
        let profileB = both.saveArea(for: "test.two")
        try profileA.write(save, to: "slot-0")
        try check(profileB.read(Bookmark.self, from: "slot-0") == nil, "save isolation")
        let words = Data(#"{"lines":{"t":{"text":"新译"}},"titles":{"test":"序幕"}}"#.utf8)
        let name = Data(#"{"lines":{"t":{"name":"甲"}}}"#.utf8)
        let original = Data(#"{"lines":{"t":{"name":"乙","text":"物語"}},"titles":{"test":"序章"}}"#.utf8)
        try writePack([("Locales/zh.json", words)], project: "test.one")
        let (onePatch, updated) = try PackInstaller<TestDigest>(paths: both).install(package)
        try check(updated.story.projectID == "test.one", "targeted another work")
        try writePack([("Locales/zh.json", name), ("Locales/ja.json", original)], project: "test.one")
        let (twoPatches, merged) = try PackInstaller<TestDigest>(paths: onePatch).install(package)
        try check(merged.line("t")?.zh == "新译" && merged.line("t")?.name == "甲", "text/name merge")
        try check(merged.line("t")?.ja == "物語" && merged.line("t")?.nameJa == "乙", "source update")
        try check(merged.story.scenes.first?.title == "序幕", "scene name update")
        try check(merged.story.scenes.first?.title(in: .ja) == "序章", "alternate title update")
        let (alternate, untouched) = try twoPatches.activate("test.two")
        try check(untouched.line("t")?.zh == "ok", "project localization isolation")
        let invalid = Data(#"{"lines":{"no-such-id":{"text":"bad"}}}"#.utf8)
        try writePack([("Locales/zh.json", invalid)], project: "test.one")
        do {
            _ = try PackInstaller<TestDigest>(paths: alternate).install(package)
            throw CheckError("invalid locale ID accepted")
        } catch ReaderError.invalidLocale { }
        let current = MediaPaths(documents: docs, packaged: bundle, storage: storage)
        try check(current.catalog.selected == "test.two", "failed install switched work")
        try check(try current.activate("test.one").1.line("t")?.zh == "新译", "reopened translated work")
    }

    static func exercise(_ index: StoryIndex) throws {
        var reader = try ReaderCore(index: index)
        var chapterCount = 0
        for scene in index.story.scenes where scene.included {
            try reader.start(chapter: scene.id)
            chapterCount += 1
        }
        var visited = Set<String>()
        var runs = 0
        for start in [index.firstPC, index.additionalPC].compactMap({ $0 }) {
            for strategy in 0 ..< 8 {
                try reader.start(at: start)
                var turns = 0
                var stops = 0
                while !reader.finished {
                    guard stops < 120_000 else { throw CheckError("nonterminating route") }
                    if reader.awaitingChoice {
                        let option = (strategy >> (turns % 3)) % reader.choices.count
                        let before = reader.snapshot()
                        try reader.restore(before)
                        try reader.advance(choice: option)
                        turns += 1
                    } else {
                        if let key = reader.current?.id { visited.insert(key) }
                        try reader.advance()
                    }
                    stops += 1
                }
                runs += 1
            }
        }
        print("PASS: \(index.positions.count) addresses, \(chapterCount) chapter starts, \(runs) sample traversals, \(visited.count) unique lines visited")
    }
}
