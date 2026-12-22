import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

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
    static func testRecalls(_ index: StoryIndex) throws {
        var reader=try ReaderCore(index:index)
        try reader.start(recall:"morning",settings:[7:2])
        try check(reader.cursor.flags[7]==1 && reader.current?.id=="b.1","recall initial state")
        try reader.advance()
        try check(reader.current?.id=="c.1" && reader.cursor.recall?.segment==1,"serial recall")
        let snapshot=try JSONEncoder().encode(reader.snapshot())
        var resumed=try ReaderCore(index:index)
        try resumed.restore(JSONDecoder().decode(Bookmark.self,from:snapshot))
        try check(resumed.cursor==reader.cursor,"recall checkpoint")
        try resumed.rewind(to:0)
        try check(resumed.current?.id=="b.1" && resumed.cursor.recall?.segment==0,"reversible segment")
        try reader.advance()
        try check(reader.finished && reader.choices.isEmpty,"cannot run past last recall segment")
        try reader.start(recall:"clock",settings:[:])
        for _ in 0..<3 { try reader.advance() }
        try check(reader.finished && reader.choices.isEmpty,"do not enter following route choice")
        try reader.start(chapter:"demo-a")
        for _ in 0..<3 { try reader.advance() }
        try check(reader.awaitingChoice && reader.cursor.recall==nil,"ordinary play is unchanged")
        var bad=reader.snapshot()
        var cursor=bad.cursor
        cursor.recall=RecallPosition(id:"morning",segment:8)
        bad=Bookmark(cursor:cursor,trail:[],timestamp:bad.timestamp,title:bad.title,preview:bad.preview)
        do { try resumed.restore(bad); throw CheckError("unbounded recall") }
        catch ReaderError.outdated {}
        print("PASS: catalogue recall flags, sequential chapter limits, save restore and menu boundaries")
    }

    static func testGalleryDetails() throws {
        let manifest = #"[{"bg":"Art/clock.png","layers":[{"path":"Art/face.png"}],"details":[{"layers":[{"path":"Art/day.png","tests":[{"flag":18,"op":"==","value":0}]}],"dim":true},{"layers":[{"path":"Art/hand.png"}]}]},{"bg":"Art/clock.png","layers":[{"path":"Art/high.png"}]},{"bg":"Art/pier.png"}]"#
        let plates = try JSONDecoder().decode([PicturePlate].self,from:Data(manifest.utf8))
        try check(plates.allSatisfy(\.valid), "catalogue details validate")
        let pages = plates.map { $0.frame(flags:[:]) }
        let motions = PlateNavigation.sequences(plates,flags:[18:0])
        let details = motions[pages[0]] ?? []
        try check(details.count == 2 && motions[pages[1]] == nil, "detail selection is composition-specific")
        try check(RenderPlan(details[0], canvas:.standard).shadeBefore == 2, "shade follows base expression")
        try check(details[0].layers.map(\.path) == ["Art/face.png","Art/day.png"] && details[1].shadeBefore == nil,
                  "use only layers owned by this step")
        try check(PlateNavigation.sequences(plates,flags:[18:1])[pages[0]]?.count == 1,"hidden layers have no empty step")
        typealias Cursor = PlateNavigation.Cursor
        func turn(_ page:Int,_ detail:Int,_ step:Int,skip:Bool=false) -> Cursor? {
            PlateNavigation.advance(in:pages,details:motions,from:Cursor(page:page,detail:detail),step:step,skip:skip)
        }
        try check(turn(0,0,1) == Cursor(page:0,detail:1) && turn(0,1,1) == Cursor(page:0,detail:2),"detail forward")
        try check(turn(0,2,1) == Cursor(page:1,detail:0) && turn(1,0,-1) == Cursor(page:0,detail:2),"detail reversible")
        try check(turn(0,1,1,skip:true) == Cursor(page:2,detail:0),"group skip bypasses remaining frames")
        try check(turn(0,1,-1) == Cursor(page:0,detail:0) && turn(0,0,-1) == nil,"detail return to start")
        try check(turn(0,4,1) == nil && turn(2,0,1) == nil && turn(0,0,0) == nil,"out-of-range input")
        for bad in [#"{"bg":"Art/a.png","details":[]}"#,
                    #"{"bg":"Art/a.png","details":[{"layers":[{"path":"Art/../x.png"}]}]}"#] {
            try check(!(try JSONDecoder().decode(PicturePlate.self,from:Data(bad.utf8))).valid,"reject invalid detail")
        }
    }

    static func testArchivedChoicesAndSamples() throws {
        let fixture = #"""
        {"id":"dock","title":"灯塔","theme":{"style":"default","listening":[
          {"key":"bell","kind":"sample","sampleChannel":1,"title":"值班员","ms":500},
          {"key":"harbor","kind":"sample","sampleChannel":0,"title":"其他角色","ms":500}]},
         "scenes":[{"id":"s","title":"港湾","lines":[
          {"id":"x","zh":"A","name":"领航员","voiceRole":"值班员","voiceChannel":1,"voice":"x"},
          {"id":"y","zh":"B","name":"旅人","voiceChannel":0,"voice":"y"},
          {"id":"z","zh":"C"}]}],
         "flow":{"start":0,"entries":{"s":0},"code":[{"line":"x"},REPLACE,{"line":"y"},
           {"end":true,"stopKey":40},{"line":"z"},{"end":true,"stopKey":41}]ARCHIVE}}
        """#
        let menu = #"{"stopKey":30,"choices":[{"label":"A","target":2},{"label":"B","target":4}]}"#
        func parse(_ input:String) throws -> StoryIndex {
            try StoryIndex(story: JSONDecoder().decode(Story.self,from:Data(input.utf8)))
        }
        let old = fixture.replacingOccurrences(of:"REPLACE",with:menu).replacingOccurrences(of:"ARCHIVE",with:"")
        let current = fixture.replacingOccurrences(of:"REPLACE",with:#"{"target":4}"#)
            .replacingOccurrences(of:"ARCHIVE",with:",\"legacyMenus\":[\(menu)]")
        let index = try parse(current)
        try check(index.channelSamples.map(\.key) == ["harbor","bell"],"sound table order")
        try check(index.referenceClips.count == 1 && index.referenceClips["值班员"]?.key == "bell",
                  "match the channel to the actor rather than the printed speaker name")
        var previous = try ReaderCore(index:parse(old))
        try previous.advance()
        try check(previous.awaitingChoice,"archive source menu")
        let data = try JSONEncoder().encode(previous.snapshot())
        for choice in 0...1 {
            var updated = try ReaderCore(index:index)
            try updated.advance()
            try check(updated.current?.id == "z" && !updated.awaitingChoice,"fresh play follows score")
            try updated.restore(JSONDecoder().decode(Bookmark.self,from:data))
            try check(updated.awaitingChoice && updated.cursor.stopKey == 30,"restore retired menu")
            try updated.advance(choice:choice)
            try check(updated.current?.id == (choice == 0 ? "y" : "z"),"old menu retains destination")
        }
        for (from,to) in [(#""sampleChannel":1"#,#""sampleChannel":0"#),
                          (#""sampleChannel":1"#,#""sampleChannel":255"#),
                          (#""kind":"sample""#,#""kind":"take""#),
                          (#""stopKey":30"#,#""stopKey":41"#),
                          (#""target":2"#,#""target":6"#),
                          (#"{"end":true,"stopKey":41}"#,#"{"line":"z"}"#)] {
            let broken=current.replacingOccurrences(of:from,with:to)
            do { _ = try parse(broken); throw CheckError("accepted invalid sample or legacy cursor") }
            catch is ReaderError { }
        }
        var prefs=Preferences()
        prefs.useMarginText=true
        prefs.frameOpacity=0.2
        prefs.borderOpacity=0.7
        prefs.useMarginText=false
        try check(prefs.borderOpacity==1,"old document has a visible frame")
        prefs.borderOpacity=0.4
        prefs.frameOpacity=0.6
        var saved=try JSONDecoder().decode(Preferences.self,from:JSONEncoder().encode(prefs))
        try saved.checkDocument(flags:[:])
        try check(saved.frameOpacity==0.6 && saved.borderOpacity==0.4,"overlay border survives reload")
        saved.useMarginText=true
        try check(saved.frameOpacity==0.2 && saved.borderOpacity==0.7,"outside plate is independent")
        print("PASS: archived menu restores both destinations, bound samples and independent text borders")
    }

    static func main() throws {
        try testArchivedChoicesAndSamples()
        try testGalleryDetails()
        try testLandscapeTargets()
        try testRendererOptions()
        try testMediaExtensions()
        let sample = try InterfaceDemo.sample()
        try testRecalls(sample)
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
        let after = reader.snapshot()
        try reader.restore(after)
        try reader.rewind(to: reader.trail.count-1)
        try check(reader.awaitingChoice && reader.cursor == before.cursor, "back lands on a live choice")
        try reader.advance(choice:0)
        try check(reader.current?.id == "b.1", "different branch after moving back")
        try reader.restore(after)
        try reader.advance()
        try check(reader.finished, "ending")
        try reader.restore(before)
        try reader.advance(choice: 0)
        try check(reader.current?.id == "b.1", "first branch after loading")
        try reader.rewind(to: 1)
        try check(reader.current?.id == "a.2", "rewind")
        try check(reader.trail.count == 1, "pruned timeline")
        try runProgram()
        try testNavigationAndPatch()
        try testInstaller(save: before)
        let f=FrameSpec(background:"A"), g=FrameSpec(background:"B")
        let album=[f,f,f,g,g]
        try check(PlateNavigation.next(in:album,from:0,step:1,skipExpressions:true)==3,"skip expression variants")
        try check(PlateNavigation.next(in:album,from:4,step:-1,skipExpressions:true)==2,"back across expression variants")
        try check(PlateNavigation.next(in:album,from:0,step:-1,skipExpressions:false)==nil,"no negative gallery index")
        try testSaveBank(before)
        try testDocuments(sample, sample: before)
        try testMissingChapter()
        try testPitch()
        try testVoiceWindow()
        print("PASS: paths, imports, rollback, voice fallback, saves, subtitles and branching")
        if CommandLine.arguments.count == 4, CommandLine.arguments[1]=="--compat" {
            func index(_ arg: String) throws -> StoryIndex {
                let raw = try Data(contentsOf:URL(fileURLWithPath:arg),options:.mappedIfSafe)
                return try StoryIndex(story:JSONDecoder().decode(Story.self, from:raw))
            }
            try testMigration(index(CommandLine.arguments[2]), index(CommandLine.arguments[3]))
            return
        }
        let detailed = CommandLine.arguments.dropFirst().first == "--routes"
        for arg in CommandLine.arguments.dropFirst(detailed ? 2 : 1) {
            let data = try Data(contentsOf: URL(fileURLWithPath: arg), options: .mappedIfSafe)
            let index = try StoryIndex(story: JSONDecoder().decode(Story.self, from: data))
            try exercise(index)
            if detailed { try verifyRoutes(index, source:URL(fileURLWithPath:arg)) }
        }
    }

    static func testMediaExtensions() throws {
        let data = #"""
        {
          "id":"org.example.river","start":"quay",
          "theme":{"style":"original","sprites":{"staff":"Art/main.png"},
                   "creditPages":["staff"],"standingShift":0.1875,"centreFront":false,
                   "sourceLayers":["Art/glint.png"],"sharedGalleryFlags":[99],
                   "pictureIndex":{"Art/old.png":"Art/old-index.png","Art/current.png":"Art/new-index.png"},
                   "galleryToggles":[{"flag":25,"label":"光影","enabled":false}],
                   "pictures":[{"bg":"Art/old.png","layers":[{"path":"Art/sun.png","tests":[{"flag":99,"op":"==","value":0}]}]},
                               {"bg":"Art/old.png"},{"bg":"Art/current.png"}],
                   "intro":{"path":"Movie/demo.mp4","cues":[
                      {"start":0.5,"end":1.6,"text":"Sea"},
                      {"start":1.6,"end":8,"text":"River"}]},
                   "cover":{"top":0.566,"width":0.542,"caption":0.526,"left":0.034375},
                   "cast":[{"name":"Coast","poses":[{"name":"Day","path":"Art/day.png"}],
                            "faces":[{"name":"Rain","path":"Art/rain.png","preview":"Art/preview.png"}]}]},
          "toggles":[{"flag":99,"label":"Rain","enabled":true}],
          "scenes":[{"id":"quay","title":"Pier","lines":[
             {"id":"q.1","zh":"渡口","name":"陌生人","voice":"one","voiceRole":"记录员","bg":"Art/base.png",
              "layers":[{"path":"Art/rain.png","tests":[{"flag":99,"op":"==","value":1},{"flag":25,"op":"!=","value":1}]},
                        {"path":"Art/sun.png","tests":[{"flag":99,"op":"==","value":0}]}],
              "insert":{"flag":99,"steps":[{"milliseconds":100,"layers":[{"path":"Art/waves.png"}]}]}},
             {"id":"q.2","zh":"天色","bg":"Art/shore.png","variant":{"flag":21,"value":1,"bg":"Art/storm.png"}}]}]
        }
        """#
        let story = try JSONDecoder().decode(Story.self,from:Data(data.utf8))
        let index = try StoryIndex(story:story)
        guard let theme = story.theme, let film = theme.intro,
              let scene = index.line("q.1"), let set = theme.cast?.first else { throw CheckError("new media") }
        try check(scene.speaker=="陌生人" && index.speakers==["记录员"],"preserve an alias without changing actor settings")
        try check(film.valid && film.caption(at:0) == nil && film.caption(at:0.5) == "Sea", "caption start")
        try check(film.caption(at:1.6) == "River" && film.caption(at:8) == nil, "caption exclusive end")
        try check(!MediaPaths.validFilm("Movie/../clip.mp4") && !MediaPaths.validFilm("Movie/a.mov"),"movie safety")
        try check(set.frame(background:nil,pose:0,face:0).layers.map(\.path) == ["Art/day.png","Art/rain.png"],"portrait order")
        for h in [320,360,375,402,430,503,540,680,834,1024] {
            let layout = StageLayout(CGSize(width:CGFloat(h)*16/9,height:CGFloat(h)))
            for count in 5...6 {
                let grid = CoverGrid(layout,profile:theme.cover,entries:count)
                let rows = CGFloat((count+grid.columns-1)/grid.columns)
                try check(grid.row >= 44 && grid.y+rows*grid.row <= layout.height,"menu touch and fit")
                try check(grid.buttonWidth >= 90 && grid.x + grid.width <= layout.width,"menu width")
                try check(grid.y>grid.captionY && grid.captionY>=layout.height*0.49,"title clearance")
            }
        }
        var board=PortraitBoard()
        board.active=0
        board.move(.actor,count:1,by:1)
        board.active=2
        board.choose(.actor,0)
        let composed=board.frame(cast:[set],backdrops:["Art/sky.png"],canvas:.standard)
        try check(composed.layers.map(\.x)==[-320,-320,320,320,0,0],"three positions")
        let shifted = board.frame(cast:[set],backdrops:[],canvas:.standard,shift:theme.standingShift ?? 0)
        try check(shifted.layers.map(\.x)==[-240,-240,240,240,0,0] && theme.centreFront == false,"book-specific positions")
        var preferences = Preferences()
        preferences.toggles[25] = true
        try check(preferences.initialFlags(story.toggles)[25] == nil, "gallery overrides cannot enter the story")
        try check(preferences.initialFlags(story.catalogueSwitches)[25] == 1, "gallery-only preview")
        try check(story.documentSwitches.count == 2 && story.catalogueSwitches.map(\.flag) == [99,25], "gallery switch export")
        try check(index.album(3,read:[],history:[],settings:[:]).first?.bg == "Art/glint.png", "isolated original layers")
        try check(MediaPaths.validGraphic("Art/立绘/姿势.png") && !MediaPaths.validGraphic("Art/../音频.png"),"layer roots")
        let sunny = index.album(2,read:[],history:[],settings:[99:0])
        let cloudy = index.album(2,read:[],history:[],settings:[99:1])
        try check(sunny.count==3 && sunny.first?.layers.first?.path=="Art/sun.png" && cloudy.count==2,"catalogue conditional uniqueness")
        try check(set.faces.first?.preview == "Art/preview.png", "portrait picker has separate artwork")
        let shortcuts = theme.pictureIndex ?? [:]
        try check(PlateNavigation.shortcuts(sunny, thumbnails:shortcuts) == [0,2], "group jump includes alternatives")
        try check(PlateNavigation.shortcuts(cloudy, thumbnails:shortcuts) == [0,1], "flag changes recalculate groups")
        try check(sunny[0].bg == "Art/old.png" && sunny[0].layers.first?.path == "Art/sun.png",
                  "thumbnail cannot substitute for the scene")
        let oldPage = index.album(1,read:["q.1"],history:[scene.frameRecord(flags:[25:0,99:1])!],settings:[99:0])
        try check(oldPage.count==2 && oldPage[1].layers.last?.path=="Art/waves.png","history preserves insert flags")
        let skipped = index.album(1,read:["q.1"],history:[scene.frameRecord(flags:[25:0,99:0])!],settings:[99:1])
        try check(skipped.count==1 && skipped[0].layers.last?.path=="Art/sun.png","no unvisited inserts")
        board.centreFront=false
        board.active=0
        board.choose(.actor,-1)
        let two=board.frame(cast:[set],backdrops:[],canvas:.standard)
        try check(two.layers.map(\.x)==[0,0,320,320] && two.bg == nil,"independent cast slots")
        let mix=Preferences.defaults(for:InitialMix(speech:0.8,effects:0.7,music:0.6))
        try check(mix.volume==0.8 && mix.effectVolume==0.7 && mix.musicVolume==0.6,"per-book mix")
        var reader = try ReaderCore(index:index)
        try reader.start(at:0,flags:[25:0,99:1])
        var faded = scene
        faded.screenColor = 0x141F2F
        let obscured = FrameSpec(faded, flags:reader.cursor.flags, step:0)
        try check(obscured.bg == nil && obscured.layers.isEmpty && faded.layers != nil,
                  "an authored opaque fade cannot expose the previous image to history or export")
        let picture = FrameSpec(scene,flags:reader.cursor.flags,step:0)
        try check(picture.layers.map(\.path)==["Art/rain.png","Art/waves.png"],"route layers")
        try check(FrameSpec(scene,flags:[25:1,99:1]).layers.isEmpty, "independent predicates")
        let key=scene.frameRecord(flags:reader.cursor.flags)!
        let history=FrameHistory([key,"alt:q.2"],index:index)
        try check(history.states(for:scene.id)==[[25:0,99:1]],"gallery state")
        try check(history.states(for:"q.2")==[[21:1]],"legacy state")
        try reader.advance()
        reader.applySettings([25:1,99:0])
        try reader.rewind(to:0)
        try check(reader.cursor.flags[25]==0 && reader.cursor.flags[99]==0,"preferences through rewind")
        try check(FrameSpec(scene,flags:reader.cursor.flags,step:0).layers.map(\.path)==["Art/sun.png"],"disable insert")
        print("PASS: native movie cues, portrait composition, adaptable title, route-dependent layers and gallery state")
    }

    static func testRendererOptions() throws {
        let suite = "test.render.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { throw CheckError("defaults") }
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = RendererOptions(defaults: defaults)
        try check(first.pace == .high && first.resolution == .screen && first.prefetch, "normal display")
        try check(first.metalFX && !first.counter && !first.appleHUD, "default spatial scaling, opt-in diagnostics")
        let standardSpeech = SpeechOptions(defaults:defaults)
        try check(!standardSpeech.enabled && standardSpeech.lookahead == 2, "local speech must be opt-in")
        defaults.set(true, forKey:"SpeechLocalMandarin")
        defaults.set("3", forKey:"SpeechPreloadDepth")
        let customSpeech = SpeechOptions(defaults:defaults)
        try check(customSpeech.enabled && customSpeech.lookahead == 3, "read system speech settings")
        defaults.set("999", forKey:"SpeechPreloadDepth")
        try check(SpeechOptions(defaults:defaults).lookahead == 2, "bound speculative voice work")
        defaults.set(false, forKey: "RendererMetalFX")
        try check(!RendererOptions(defaults: defaults).metalFX, "preserve manual disable")
        defaults.removeObject(forKey: "RendererMetalFX")
        try check(RendererOptions(defaults: defaults).metalFX, "restore default spatial scaling")
        defaults.set("adaptive", forKey: "RendererCadence")
        defaults.set("p1080", forKey: "RendererResolution")
        defaults.set(false, forKey: "RendererPreload")
        for name in ["RendererMetalFX", "MetalHUDForceEnabled", "RendererFrameCounter"] {
            defaults.set(true, forKey: name)
        }
        try check(first.spatialColor == .perceptual && !first.hdrDisplay, "SDR default")
        defaults.set(true, forKey:"RendererHDRDisplay")
        try check(RendererOptions(defaults: defaults).hdrDisplay, "independent EDR switch")
        for mode in SpatialColor.allCases {
            defaults.set(mode.rawValue, forKey:"RendererColorMode")
            try check(RendererOptions(defaults:defaults).spatialColor == mode, "MetalFX native mode")
        }
        defaults.set("unsupported", forKey:"RendererColorMode")
        let updated = RendererOptions(defaults: defaults)
        try check(updated.spatialColor == .perceptual, "fallback mode")
        try check(updated.pace == .adaptive && updated.resolution == .p1080, "read Settings")
        try check(!updated.prefetch && updated.metalFX && updated.counter && updated.appleHUD, "switches")
        defaults.set("invalid", forKey: "RendererCadence")
        try check(RendererOptions(defaults: defaults).pace == .high, "recover from unknown option")
        try check(DisplayPace.high.target(limit: 120) == 120, "120 Hz")
        defaults.set("hz90",forKey:"RendererCadence")
        try check(RendererOptions(defaults:defaults).pace.target(limit:120)==90,"90 Hz option")
        try check(DisplayPace.hz90.target(limit:60)==60 && DisplayPace.hz90.target(limit:120,constrained:true)==60,"90 Hz budget")
        var player = Preferences()
        let normal=player.seconds(for:"潮汐和钟声")
        player.cycleSpeed()
        try check(player.rateLabel=="1.25×" && player.seconds(for:"潮汐和钟声")<normal,"speed presets")
        player.setPitch(-2,speaker:"A",language:.ja)
        player.speed=2
        try check(abs(player.seconds(for:"潮汐和钟声")*2-normal)<0.001 && player.pitch(for:"A",language:.ja)==(-2),"pitch and rate are independent")
        player.stopOnTurn=false
        player.autoWait=9999
        player.setConfirm(.load,false)
        player.femaleVolume=0.5
        player.otherVolume=0.5
        player.choose("sample",1)
        let restored=try JSONDecoder().decode(Preferences.self,from:JSONEncoder().encode(player))
        try check(restored.autoWait==8500 && !restored.stopOnTurn && !restored.confirm(.load) && restored.choice("sample")==1,"persist game options")
        try check(restored.groupGain(0)==0.25 && restored.groupGain(1)==0.5 && restored.groupGain(12)==1,"group levels")
        try check(restored.rateLabel=="2×","rate label")
        try check(DisplayPace.high.target(limit: 60) == 60, "60 Hz device")
        try check(DisplayPace.high.target(limit: 120, moving:false) == 120, "sustained 120 target")
        try check(DisplayPace.adaptive.target(limit: 120, moving:false) == 0, "idle")
        try check(DisplayPace.adaptive.target(limit: 120, constrained:true) == 60, "low power")
        try check(DisplayPace.high.target(limit: 120, moving:false, constrained:true) == 0, "cool down")
        for p in DisplayPace.allCases {
            try check(p.target(limit: 120, active:false) == 0, "suspend")
        }
        let canvas = CanvasSpec.standard
        let screen = CGSize(width:874, height:402)
        let targets: [(DisplayResolution,Int,Int)] = [
            (.screen,2144,1206),(.source,1280,720),(.p720,1280,720),(.p1080,1920,1080),(.p1440,2144,1206)]
        for (limit,w,h) in targets {
            let output = PresentationSize.resolve(canvas, inside:screen, scale:3, limit:limit)
            try check(output == CanvasSpec(width:w,height:h), "phone resolution \(limit)")
            try check(PresentationSize.canScale(from:canvas,to:output) == (w > 1280), "FX \(limit)")
        }
        let square = CanvasSpec(width:1800,height:1800)
        let bounded = PresentationSize.resolve(square,inside:CGSize(width:900,height:700),scale:2,limit:.p1080)
        try check(bounded == CanvasSpec(width:1080,height:1080), "different source aspect")
        try check(!PresentationSize.canScale(from:square,to:bounded), "bypass when shrinking")
        try check(PresentationSize.resolve(canvas, inside:.zero,scale:2,limit:.screen) == nil, "layout pending")
        for expected in [60,90,120] {
            var meter = FrameMeter()
            var last: (Int,Double)?
            for index in 0...expected {
                if let report = meter.present(1 + Double(index)/Double(expected)) { last = report }
            }
            try check(last?.0 == expected && abs((last?.1 ?? 0)-1000/Double(expected)) < 0.01, "cadence")
            try check(meter.present(20) == nil && meter.present(19) == nil, "idle and out of order")
        }
        print("PASS: system preferences, display pacing, power limits, presentation sampling and source resolution")
    }

    static func testLandscapeTargets() throws {
        var path = ReaderPanels()
        for item in [ReaderPanel.settings,.history,.bookmarks,.speakers,.library,.chronicle] {
            path.open(.menu)
            path.open(item)
            path.open(item)
            try check(path.current == item && path.containsMenu,"menu child opened once")
            path.back()
            try check(path.current == .menu, "one level back")
            path.dismiss()
            path.open(item)
            path.back()
            try check(path.current == nil && !path.containsMenu,"no stale menu for dock entry")
        }
        path.open(.menu)
        path.open(.chronicle)
        path.open(.gallery)
        path.open(.chronicle)
        path.open(.manage)
        path.open(.works)
        for item in [ReaderPanel.manage,.chronicle,.menu] {
            path.back()
            try check(path.current == item, "preserve navigation chain")
        }
        path.back()
        path.back()
        try check(path.current == nil,"no parent under menu")
        print("PASS: menu, nested panels, direct dock and explicit dismissal")
        for size in [CGSize(width:49,height:212), CGSize(width:88,height:315), CGSize(width:137,height:382)] {
            for point in [CGFloat(15), 18, 22, 28] {
                let grid = SubtitleColumnGrid(size:size, point:point)
                let first = grid.center(column:0, row:0)
                let next = grid.center(column:0, row:1)
                let last = grid.center(column:grid.columns-1, row:grid.cells-1)
                try check(first.x - point / 2 <= 2.5, "short text starts against the left inset")
                try check(first.x == next.x && next.y > first.y, "read down the column")
                try check(first.x <= last.x && last.x + point/2 <= size.width, "no clipped columns")
                try check(last.y + point/2 <= size.height - 16, "reserve the page counter")
                if grid.columns > 1 {
                    let second = grid.center(column:1, row:0)
                    try check(second.x > first.x && second.y == first.y, "next column to the right")
                }
                let phrase = Array("「天亮了……」她顿了一下，接着说——「快看！」")
                var restored = [Character]()
                while restored.count < phrase.count {
                    let start = restored.count
                    let end = SubtitleColumnGrid.breakBefore(min(phrase.count,start+grid.cells),
                                                                 start:start,in:phrase)
                    try check(end > start && end <= start+grid.cells, "column must make progress")
                    restored += phrase[start..<end]
                }
                try check(restored == phrase, "no dropped or duplicated glyphs")
            }
        }
        for h in [CGFloat(44),54,72,95,112] {
            for line in [CGFloat(17),23,29,36] {
                let grid = SubtitleRowGrid(height:h,lineHeight:line)
                let first = grid.center(0,count:1,alignTop:true)
                let same = grid.center(0,count:grid.rows,alignTop:true)
                let last = grid.center(grid.rows-1,count:grid.rows,alignTop:true)
                try check(first == same && first-line/2 <= 5 && first >= line/2, "aligned to top of tablet bar")
                try check(last + line/2 <= h, "last visible baseline fits")
                try check(abs(grid.center(0,count:1,alignTop:false)-h/2) < 0.01, "center overlay")
            }
        }
        print("PASS: sidebar left, tablet top, overlay centered, punctuation and page counter")
        for (w,h,edge,base) in [(874,402,62,21),(874,402,0,0),(956,440,62,21),(852,393,59,21),(882,404,66,22),(898,412,68,24),(984,456,72,25),(928,428,58,23),(876,398,56,20),(932,430,59,21),(896,414,44,21),(812,375,44,21),(1210,834,0,20),(1133,744,0,20),(1366,1024,0,20)] {
            let field = Playfield(CGSize(width:w,height:h), edge:CGFloat(edge), bottom:CGFloat(base))
            try check(field.outside && field.keys.count == 8,"separate controls")
            let bounds = CGRect(origin:.zero, size:field.screen)
            for remaining in [true,false] {
                for right in [true,false] {
                    let model = ReaderMargins(field,marginText:remaining,cameraRight:right)
                    let region = SwipeRegion(model.scene,in:field.screen)
                    try check(region.accepts(CGPoint(x:model.scene.width/2,y:model.scene.height/2)),"centre slide")
                    try check(!region.accepts(CGPoint(x:model.scene.width/2,y:field.screen.height-1-model.scene.minY)),"gesture at Home edge")
                    if let bank = model.text {
                        let reading = SwipeRegion(bank,in:field.screen)
                        try check(reading.accepts(CGPoint(x:bank.width/2,y:bank.height/2)),"text gestures still work")
                        try check(!reading.accepts(CGPoint(x:bank.width/2,y:field.screen.height-1-bank.minY)),"no accidental history from system swipe")
                    }
                    let rectangles = Array(model.commands.values) + [model.speaker,model.text].compactMap { $0 }
                    let full = CGRect(origin:.zero,size:field.screen)
                    try check(model.commands[.previous] != nil && model.commands[.turn] != nil, "bidirectional navigation")
                    try check(model.textOutside == remaining, "both placement modes \(w)")
                    try check(model.commands[.rate] != nil, "visible rate control")
                    try check(model.commands[.dialogue] != nil || remaining, "overlay toggle")
                    if let name = model.speaker {
                        try check(name.height >= (w == 1133 ? 44 : 52),"enlarged replay button")
                    }
                    let minSize: CGFloat = (w == 1210) ? 44.0 * CGFloat(w) / CGFloat(h) : 43.99
                    for (i,button) in rectangles.enumerated() {
                        try check(button.width >= minSize && button.height >= minSize, "key too small \(w) \(i) \(button)")
                        try check(full.insetBy(dx:-0.1,dy:-0.1).contains(button), "offscreen \(w) \(button)")
                        try check(!button.intersects(model.scene.insetBy(dx:0.1,dy:0.1)), "art covered \(button)")
                        try check(!model.trimRects.contains { $0.intersects(button) }, "decoration under button")
                        try check(rectangles.enumerated().allSatisfy { j,v in i == j || !v.intersects(button) }, "two controls collide \(w) \(i)")
                        if w == 874 {
                            let cutout = CGRect(x:right ? 812 : 0,y:129,width:62,height:144)
                            try check(!button.intersects(cutout), "island covers control")
                        }
                    }
                }
            }
            for (i,key) in field.keys.enumerated() {
                try check(!key.intersects(field.scene) && bounds.contains(key),"key clear of source art \(w) \(key) \(field.scene)")
                try check(key.width >= 44 && key.height >= 44,"outer key size")
                try check(field.keys.enumerated().allSatisfy { (j,b) in i == j || !key.intersects(b) },"no key collisions")
                if w == 874 {
                    try check(!key.intersects(CGRect(x:0,y:129,width:874,height:144)),"camera zone clear")
                    try check(abs(field.scene.width*3-2144)<0.0001 && field.scene.height==402,"full-height 17 Pro stage")
                }
            }
        }
        for (w,h) in [(640,480),(960,540),(1920,1080),(2560,1080),(3840,2160),(900,1600)] {
            let canvas = CanvasSpec(width:w,height:h)
            try check(canvas.valid,"canvas")
            let box = canvas.fit(in:CGSize(width:874,height:402))
            try check(abs(box.width/box.height-canvas.aspect)<0.001 && box.width<=874.01 && box.height<=402.01,"aspect fit")
        }
        try check(!CanvasSpec(width:8192,height:8192).valid && !CanvasSpec(width:0,height:720).valid,"limit bitmap costs")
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
        for page in 0 ..< 512 {
            for cell in 0 ..< StageLayout.perPage {
                if let n = StageLayout.slot(page,cell) {
                    try check(slots.insert(n).inserted, "duplicate file slot")
                }
            }
        }
        try check(slots == Set(1 ... (512 * StageLayout.perPage)), "save page overflow")
        try check(StageLayout.slot(0,-1) == nil && StageLayout.slot(55,10) == 1001 && StageLayout.slot(Int.max,2) == nil, "unbounded save count with checked arithmetic")
    }

    static func testDocuments(_ index: StoryIndex, sample: Bookmark) throws {
        let fs = FileManager.default
        let area = fs.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fs.removeItem(at: area) }
        func paths(_ name: String) -> MediaPaths {
            let place = area.appendingPathComponent(name)
            return MediaPaths(documents: place.appendingPathComponent("Documents"),
                              packaged: place.appendingPathComponent("Content"),
                              storage: place.appendingPathComponent("Private"))
        }
        let old = try SaveTransfer(paths: paths("one"), index: index)
        let new = try SaveTransfer(paths: paths("two"), index: index)
        let docs = old.docs
        let key: [Int:Bool] = [1234:true]
        let prefs = Preferences()
        let created = try docs.load(defaults: prefs, flags: key, japanese: true)
        try check(fs.fileExists(atPath: docs.settingsURL.path), "editable preferences were not created")
        var copy = created.value
        copy.speed = 1.65
        copy.bold = true
        copy.insertWait = 1450
        copy.setConfirm(.load, false)
        copy.setPitch(-1.7, speaker: "Captain", language: .ja)
        copy.toggles[1234] = false
        let edited = try docs.publish(copy, flags: key, replacing: created.bytes)
        let read = try docs.load(defaults: prefs, flags: key, japanese: true).value
        try check(read.speed == 1.65 && read.bold && read.toggles[1234] == false && read.insertWait == 1450
                  && !read.confirm(.load) && read.pitch(for:"Captain",language:.ja) == -1.7, "lost edited values")
        do {
            _ = try docs.publish(prefs, flags: key, replacing: created.bytes)
            throw CheckError("external edit overwritten")
        } catch ProfileDocuments.Issue.changed {}
        var invalid = copy
        invalid.speed = 999
        let malformed = try docs.encode(invalid, flags: key)
        try malformed.write(to: docs.settingsURL, options: .atomic)
        do {
            _ = try docs.load(defaults: prefs, flags: key, japanese: true)
            throw CheckError("invalid speed accepted")
        } catch ProfileDocuments.Issue.invalid {}
        try check(try Data(contentsOf: docs.settingsURL) == malformed, "damaged editor document")
        try Data("{".utf8).write(to: docs.settingsURL, options: .atomic)
        do {
            _ = try docs.load(defaults: prefs, flags: key, japanese: true)
            throw CheckError("broken JSON accepted")
        } catch ProfileDocuments.Issue.invalid {}
        try edited.write(to: docs.settingsURL, options: .atomic)
        var mark = sample
        mark.label = "关隘"
        mark.place = "港口 · 夜"
        mark.checkpoint = UUID()
        mark.textPage = 3
        try old.bank.store(mark, at: 0)
        try old.bank.store(mark, at: SaveBank.quick)
        try old.bank.store(mark, at: 1001)
        try old.bank.writeMemos([55: "远航"])
        try old.bank.profile.write(["a.1"], to: "visited")
        let archive = try old.export()
        try new.bank.store(sample, at: 0)
        try new.bank.store(sample, at: 1)
        try new.bank.store(sample, at: SaveBank.quick)
        try new.bank.writeMemos([0:"岛上"])
        let total = try new.restore(from: archive)
        let output = new.bank.library()
        let imported = new.bank.read(1001 + StageLayout.perPage)
        try check(total == 3 && output.slots.count == 6 && output.visited.contains("a.1"), "save transfer count")
        try check(output.memos[0] == "岛上" && output.memos[56] == "远航", "page annotation offsets")
        try check(imported?.cursor == mark.cursor && imported?.trail == mark.trail &&
                  imported?.place == mark.place && imported?.label == mark.label &&
                  imported?.timestamp == mark.timestamp && imported?.textPage == mark.textPage, "transfer lost checkpoint")
        try check(new.bank.read(0)?.checkpoint == sample.checkpoint &&
                  new.bank.read(1)?.checkpoint == sample.checkpoint &&
                  new.bank.read(SaveBank.quick)?.checkpoint == sample.checkpoint, "transfer clobbered existing saves")
        let source = try Data(contentsOf: archive)
        let fake = area.appendingPathComponent("broken.vnsave")
        for content in [source.dropLast(3), source + Data("no\n".utf8),
                        Data(String(decoding:source,as:UTF8.self).replacingOccurrences(of:docs.project,with:"different.story").utf8)] {
            try Data(content).write(to:fake)
            var failed = false
            do { _ = try new.restore(from:fake) } catch { failed = true }
            try check(failed && new.bank.library().slots.count == 6, "foreign or incomplete backup partially imported")
        }
        print("PASS: Files settings, external edits, validation, versioned saves, annotations, append-only transfer")
    }

    static func testSaveBank(_ original: Bookmark) throws {
        let location = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let storage = MediaPaths(documents: location, packaged: location, storage: location)
        let bank = SaveBank(profile: storage)
        defer { try? FileManager.default.removeItem(at: location) }
        var last = original
        last.checkpoint = UUID()
        last.textPage = 2
        last.place = "旧港 · 黄昏"
        try bank.writeMemos([0:"开场",91:"大厅",Int.max:"越界",2:" "])
        try check(bank.library().memos == [0:"开场",91:"大厅"], "sparse page notes")
        try bank.writeMemos([91:"夜战"])
        try check(bank.library().memos == [91:"夜战"], "empty note removes only that page")
        try check(StageLayout.displayIndex(" ０９２ ",last:100) == 91, "direct page entry")
        for wrong in ["0","-3","x","1.5","18446744073709551616","102"] {
            try check(StageLayout.displayIndex(wrong,last:100) == nil, "invalid page accepted")
        }
        try bank.store(last,at:0)
        try bank.store(original,at:SaveBank.quick)
        try bank.store(original,at:1001)
        var slots = bank.summaries()
        try check(slots.count == 3,"quick and numbered slots must not collide")
        try check(try bank.archiveLatest(&slots) == 1002,"retain previous progress")
        try check(try bank.archiveLatest(&slots) == 1002,"relaunch archive is idempotent")
        let renamed = try bank.rename(1002,label:"塔楼前")
        try check(renamed.timestamp == last.timestamp && renamed.place == "旧港 · 黄昏","rename preserves metadata")
        try check(bank.read(1002)?.trail == last.trail && bank.read(1002)?.textPage == 2,"full state and page persist")
        last.checkpoint = UUID()
        try bank.store(last,at:0)
        slots = bank.summaries()
        try check(try bank.archiveLatest(&slots) == 1003,"new progress in new slot")
        try check(slots[1002]?.displayName == "塔楼前","prior session kept")
        try bank.erase(1003)
        try check(bank.read(1003) == nil && bank.read(1002) != nil && bank.read(0) != nil,"scoped delete")
        print("PASS: automatic session archive, relaunch, custom names, place, time and removal")
    }

    static func testVoiceWindow() throws {
        let sample = String(decoding:InterfaceDemo.data,as:UTF8.self)
            .replacingOccurrences(of:#""id": "a.2""#,with:#""id": "a.2","voice":"v2""#)
            .replacingOccurrences(of:#""id": "a.3""#,with:#""id": "a.3","voice":"v3""#)
            .replacingOccurrences(of:#""id": "b.1""#,with:#""id": "b.1","voice":"other""#)
        let index = try StoryIndex(story:JSONDecoder().decode(Story.self,from:Data(sample.utf8)))
        var reader = try ReaderCore(index:index)
        var options = Preferences()
        options.voice = .zh
        let prior = reader.cursor
        let cues = reader.upcomingSpeech(options,limit:3)
        try check(cues.map(\.take) == ["v2","v3"] && cues.allSatisfy { $0.language == .zh },
                  "two takes only, no speculation past the choice")
        try check(reader.cursor == prior && reader.trail.isEmpty,"preload cannot advance or save the story")
        try check(reader.upcomingSpeech(options,limit:1).count == 1,"honor lookahead limit")
        options.volume = 0
        try check(reader.upcomingSpeech(options,limit:3).isEmpty,"do not queue muted voices")
        options.volume = 1
        for _ in 0..<3 { try reader.advance() }
        try check(reader.awaitingChoice && reader.upcomingSpeech(options,limit:3).isEmpty,"menu boundary")
        try reader.advance(choice:1)
        try check(reader.upcomingSpeech(options,limit:3).isEmpty && reader.current?.id == "c.1","correct branch")
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let pack = base.appendingPathComponent("Assets")
        let paths = MediaPaths(documents:base,packaged:pack,storage:base.appendingPathComponent("State"))
        defer { try? fm.removeItem(at:base) }
        for lang in ["ja","zh"] {
            try fm.createDirectory(at:pack.appendingPathComponent("Voice/"+lang),withIntermediateDirectories:true)
        }
        let zh = pack.appendingPathComponent("Voice/zh/v2.m4a")
        let backup = pack.appendingPathComponent("Voice/ja/v2.m4a")
        let ja = pack.appendingPathComponent("Voice/ja/v3.m4a")
        try Data([2,1,1]).write(to:zh)
        try Data([2,1]).write(to:backup)
        try Data([3,1,1]).write(to:ja)
        let cache = VoiceWindow(bytes:8,clips:2)
        try check(cache.hitPercent == nil && cache.diagnosticText.isEmpty, "no invented metrics on cold start")
        for value in [Double.nan, Double.infinity, 0, -0.01] { cache.recordInference(milliseconds:value) }
        try check(cache.diagnosticText.isEmpty, "suppress unavailable timing")
        cache.recordInference(milliseconds:45.8)
        try check(cache.inferenceMilliseconds == 45.8 && cache.diagnosticText.count == 1 &&
                  cache.diagnosticText[0].contains("ms"), "actual model duration")
        cache.recordInference(milliseconds:1359)
        try check(cache.diagnosticText[0].hasSuffix(" s"), "duration switches units")
        cache.clearSessionMetrics()
        try check(cache.diagnosticText.isEmpty, "no stale metrics after project switch")
        var sampleLine = reader.current!
        sampleLine.zh = "「清晨出发。」"
        sampleLine.ja = "朝に出発。"
        sampleLine.voiceRole = "Captain"
        if let sample = index.line("a.2"), let key = sample.voice {
            let record = SpeechPermit(project:index.story.projectID, id:sample.id, take:key, actor:"Captain",
                                      caption:sampleLine.zh, input:"清晨出发。", sourceSHA256:String(repeating:"a", count:64))
            var request = sample
            request.zh = sampleLine.zh; request.ja = sampleLine.ja
            request.voiceRole = "Captain"; request.localSpeech = record
            func permitted(_ q: Dialogue, _ lang: VoiceLanguage, _ project: String? = nil) -> Bool {
                SpeechCue(line:q, project:project ?? index.story.projectID, language:lang)?.permit != nil
            }
            try check(permitted(request,.zh) && !permitted(request,.ja) && !permitted(request,.zh,"other"), "exact cue and language")
            var edited = request; edited.zh += "！"
            var recast = request; recast.voiceRole = "Other"
            var dropped = request; dropped.localSpeech = nil
            var missing = request; missing.ja = nil
            try check([edited,recast,dropped,missing].allSatisfy { !permitted($0,.zh) }, "never synthesize edited, missing or unmarked cues")
        } else { throw ReaderError.invalidID }
        cache.schedule(cues,paths:paths)
        cache.waitForScheduledReads()
        try check(cache.stats.bytes == 6 && cache.stats.clips == 2,"read only the chosen takes")
        try check(cache.take(zh) == Data([2,1,1]) && cache.take(ja) == Data([3,1,1]),"recording priority and fallback")
        cache.schedule(cues,paths:paths)
        cache.waitForScheduledReads()
        try check(cache.hitPercent == 100 && cache.stats.reads == 2 && cache.stats.hits == 2,"avoid duplicate reads")
        try Data([4,5,6,7]).write(to:zh,options:.atomic)
        try check(cache.take(zh) == nil,"an externally replaced recording cannot be replayed stale")
        try check(cache.hitPercent == 67 && cache.diagnosticText == ["语音缓存 67%"],"cache invalidation counted as a miss")
        try fm.removeItem(at:zh)
        cache.schedule(cues,paths:paths)
        cache.waitForScheduledReads()
        try check(cache.take(backup) == Data([2,1]) && cache.take(zh) == nil,"missing imported take")
        let tiny = VoiceWindow(bytes:4,clips:1)
        tiny.schedule(cues,paths:paths)
        tiny.waitForScheduledReads()
        try check(tiny.stats.bytes <= 4 && tiny.stats.clips == 1,"bounded cache")
        for _ in 0..<100 { cache.schedule(cues,paths:paths) }
        cache.cancel(purge:true)
        cache.waitForScheduledReads()
        try check(cache.stats.bytes == 0 && cache.stats.clips == 0,"cancel stale work on memory pressure")
        print("PASS: speech lookahead, cue isolation, language fallback, cache reuse, replacement, eviction and cancellation")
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

    static func testNavigationAndPatch() throws {
        let source = #"""
        {"scenes":[
           {"id":"s","title":"S","lines":[{"id":"a","zh":"A"},{"id":"b","zh":"B"}]},
           {"id":"t","title":"T","lines":[{"id":"c","zh":"C"}]},
           {"id":"v","title":"V","interlude":true,"lines":[{"id":"d","zh":"D"},{"id":"e","zh":"E"},{"id":"f","zh":"F"}]}],
         "flow":{"entries":{"s":0,"t":3,"v":5},"start":0,"code":[
           {"line":"a"},{"add":1,"value":1},{"line":"b"},{"line":"c"},{"add":1,"value":2},{"line":"d"},
           {"stopKey":2,"preset":"p1","choices":[{"label":"one","target":7},{"label":"two","target":8}]},
           {"line":"e"},{"line":"f"},{"stopKey":5,"end":true}]}}
        """#
        let index = try StoryIndex(story: JSONDecoder().decode(Story.self, from: Data(source.utf8)))
        var r = try ReaderCore(index:index)
        try r.navigate(.jump)
        try check(r.current?.id == "c" && r.cursor.flags[1] == 1 && r.trail.count == 1, "next chapter with flags")
        try r.rewind(to:0)
        try check(r.current?.id == "a" && r.cursor.flags.isEmpty, "single undo after a jump")
        try r.advance()
        try r.navigate(.rewind)
        try check(r.current?.id == "a" && r.cursor.flags.isEmpty, "rewind clears in-scene changes")
        try r.navigate(.cut)
        try check(r.current?.id == "d" && r.cursor.flags[1] == 3, "next interlude")
        var p = Preferences()
        let unanswered = try r.next(choice:nil, preferences:p)
        try check(r.preset == "p1" && r.awaitingChoice && unanswered.isEmpty, "ask by default")
        var old = r.cursor
        old.pc = 2
        old.stopKey = nil
        old.choiceLabels = ["old A","old B"]
        try r.restore(Bookmark(cursor:old,trail:[],timestamp:Date(),title:"",preview:""))
        try check(r.cursor.pc == 6 && r.choices.map(\.label) == ["one","two"], "older open menu migrates")
        try r.start(at:5,flags:r.cursor.flags)
        try r.navigate(.rewind)
        try check(r.current?.id == "d" && !r.awaitingChoice, "restore chapter start")
        p.choose("p1",1)
        let chosen = try r.next(choice:nil,preferences:p)
        try check(chosen == ["2.1"] && r.current?.id == "f" && !r.awaitingChoice, "stable key for preset")
        try r.start(at:0)
        try r.navigate(.warp)
        try check(r.awaitingChoice && r.cursor.pc == 6 && r.cursor.flags[1] == 3, "warp stops at menu")
        try r.advance(choice:0)
        try r.navigate(.warp)
        try check(r.finished, "end before another menu")
        old=r.cursor
        old.pc=5
        old.stopKey=nil
        try r.restore(Bookmark(cursor:old,trail:[],timestamp:Date(),title:"",preview:""))
        try check(r.finished && r.cursor.pc == 9, "old ending migrates")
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

    static func testMigration(_ old:StoryIndex, _ updated:StoryIndex) throws {
        try check(old.story.projectID == updated.story.projectID, "unrelated books")
        var source = try ReaderCore(index:old)
        var current = try ReaderCore(index:updated)
        var counts = [0,0,0]
        var shifted = 0
        var menus = 0
        // Use the native archive format even for projects whose instructions were rearranged.
        let encoder=JSONEncoder(), decoder=JSONDecoder()
        let flags=[1:1, 2:3, 3:4, 4:5, 6:1, 9:2, 9991:1, 9999:0]
        var previous: Cursor?
        for (pc, op) in old.program.enumerated() {
            if let choices=op.choices, ReaderCore.available(choices,flags:flags).isEmpty {
                throw CheckError("migration test has no active option at \(pc)")
            }
            guard op.line != nil || op.choices != nil || op.end == true || op.unavailable == true else { continue }
            try source.start(at:pc,flags:flags)
            let snap=source.snapshot()
            let archive=Bookmark(cursor:snap.cursor,trail:previous.map { [$0] } ?? [],
                                 timestamp:snap.timestamp,title:snap.title,preview:snap.preview,
                                 label:"round trip",place:snap.place)
            try current.restore(decoder.decode(Bookmark.self, from:encoder.encode(archive)))
            try check(current.cursor.flags==flags, "flags changed during migration")
            if let line=op.line {
                try check(current.current?.id==line && current.scene?.id==source.scene?.id &&
                          current.current?.voice==source.current?.voice, "migrated line differs \(line)")
                counts[0]+=1
            } else if op.choices != nil {
                try check(current.awaitingChoice && current.choices.count == source.choices.count,
                          "migrated menu differs \(pc)")
                for offset in source.choices.indices {
                    try check(current.mark(for:offset)==source.mark(for:offset), "lost menu history")
                    var branch=current
                    try branch.advance(choice:offset)
                    menus+=1
                }
                counts[1]+=1
            } else {
                try check(current.finished && source.cursor.ended==current.cursor.ended,"migrated ending differs")
                counts[2]+=1
            }
            if pc != current.cursor.pc { shifted+=1 }
            if let previous {
                try current.rewind(to:0)
                try check(current.cursor.lineID==previous.lineID && current.cursor.flags==previous.flags,
                          "older trail did not survive")
            }
            previous=snap.cursor
        }
        try check(counts[0]==old.positions.count, "incomplete migration test")
        print("PASS: \(counts[0]) old lines, \(counts[1]) open menus, \(menus) available choices, \(counts[2]) final stops, \(shifted) offsets migrated")
    }

    /// A second interpreter computes witnesses outside of Swift. Every test
    /// starts at a public story entry, without writing to the live cursor.
    struct RouteReport: Decodable {
        struct Plan: Decodable {
            let start: Int
            let bits, steps, flags: [[Int]]
        }
        let summary: [String:Int]
        let playthroughs: [Plan]
    }

    static func verifyRoutes(_ index:StoryIndex, source:URL) throws {
        let planFile = source.deletingPathExtension().appendingPathExtension("routes.json")
        let report = try JSONDecoder().decode(RouteReport.self,from:Data(contentsOf:planFile))
        var seen = Set<String>(), heard = Set<String>(), visits = Set<Int>()
        var options = Set<[Int]>()
        var ends = Set<Int>()
        var reader = try ReaderCore(index:index)
        for run in report.playthroughs {
            try check(run.start == index.firstPC || run.start == index.additionalPC,"public entry")
            let toggles = Dictionary(uniqueKeysWithValues:run.bits.map { ($0[0],$0[1]) })
            try reader.start(at:run.start,flags:toggles)
            for step in run.steps {
                try check(step.count == 3 && step[0] <= step[1],"malformed route")
                for pc in step[0]...step[1] {
                    try check(reader.cursor.pc == pc, "unexpected destination, expected \(pc), got \(reader.cursor.pc)")
                    if step[2] == -2 {
                        try check(reader.finished && reader.cursor.ended, "terminal")
                        ends.insert(pc)
                        let end = reader.snapshot()
                        try reader.restore(end)
                        try check(reader.cursor == end.cursor,"terminal restore")
                    } else if step[2] == -1 {
                        guard let item = reader.current, item.id == index.program[pc].line,
                              !reader.awaitingChoice, !reader.finished else { throw CheckError("text \(pc)") }
                        if seen.insert(item.id).inserted {
                            let checkpoint = reader.snapshot()
                            try reader.restore(checkpoint)
                            try check(reader.cursor == checkpoint.cursor,"line restore \(pc)")
                            if let voice = item.voice?.clean { heard.insert(voice) }
                        }
                        try reader.advance()
                    } else {
                        let chosen = step[2]
                        guard reader.choices.indices.contains(chosen),
                              let all = index.program[pc].choices else { throw CheckError("menu \(pc)") }
                        let visible = all.indices.filter { idx in
                            (all[idx].tests ?? []).allSatisfy { $0.passes(reader.cursor.flags) }
                        }
                        try check(visible.count == reader.choices.count,"selection filtering")
                        let branch = reader.snapshot()
                        let actual = visible[chosen]
                        options.insert([pc,actual])
                        visits.insert(pc)
                        try reader.restore(branch)
                        try reader.advance(choice:chosen)
                        let result = reader.cursor
                        try reader.rewind(to:reader.trail.count-1)
                        try check(reader.cursor == branch.cursor,"choice rewind \(pc)")
                        try reader.advance(choice:chosen)
                        try check(reader.cursor == result,"deterministic choice \(pc)")
                    }
                }
            }
            let flags = Dictionary(uniqueKeysWithValues:run.flags.map { ($0[0],$0[1]) })
            try check(reader.finished && reader.cursor.flags == flags,"terminal flags")
        }
        try check(seen == Set(index.positions.keys),"inaccessible lines \(index.positions.count-seen.count)")
        try check(heard == index.speechKeys,"inaccessible speech cues")
        try check(ends.count == report.summary["stops"] && report.summary["unavailable"] == 0,"ending coverage")
        try check(options.count == report.summary["options"],"selection coverage")
        print("PASS ROUTES: \(report.playthroughs.count) playthroughs, \(seen.count) lines restored, \(heard.count) speech keys, \(visits.count) menus, \(options.count) selections rewound, \(ends.count) endings")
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
