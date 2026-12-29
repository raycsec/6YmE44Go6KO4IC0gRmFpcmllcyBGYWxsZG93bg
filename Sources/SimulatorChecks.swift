#if DEBUG && targetEnvironment(simulator)
import Foundation
import UIKit

/// Only this simulator build uses this adapter. All paths are per-test. Only
/// geometry generated in this per-launch directory can be displayed.
extension InterfaceDemo {
    static var simulatorPaths: MediaPaths? {
        guard let key=ProcessInfo.processInfo.environment["FAIRIES_SIMULATOR_PROFILE"],
              let token=UUID(uuidString:key) else { preconditionFailure("Expected an isolated profile") }
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(token.uuidString,isDirectory:true)
        return MediaPaths(documents:root.appendingPathComponent("Documents"),
                          packaged:root.appendingPathComponent("Empty"),
                          storage:root.appendingPathComponent("State"))
    }

    /// Only record the hit path and geometry of the neutral caption. Never
    /// change a gesture, insert another overlay or call a button's action.
    @MainActor static func captionHitProbe() {
        DispatchQueue.main.asyncAfter(deadline:.now()+0.45) {
            guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first(where:{ $0.activationState == .foregroundActive }),
                  let window = scene.windows.first(where:{ $0.isKeyWindow }) else { return }
            var views:[UIView] = [window]
            while let view=views.popLast() {
                if let button=view as? UIButton,
                   let id=button.accessibilityIdentifier, id == "history" || id == "subtitle-text" {
                    let box=button.convert(button.bounds,to:window)
                    var marks=[String]()
                    for x in [CGFloat(0.22),0.5,0.8] {
                        let p=CGPoint(x:box.minX+box.width*x,y:box.midY)
                        let hit=window.hitTest(p,with:nil)
                        let result=hit.map { $0 === button || $0.isDescendant(of:button) ? "+" : String(describing:type(of:$0)) } ?? "nil"
                        var parent=button.superview
                        var depth=0
                        while let check=parent {
                            depth+=1
                            if !check.isUserInteractionEnabled || check.isHidden || check.alpha<0.01 ||
                                !check.point(inside:check.convert(p,from:window),with:nil) { break }
                            parent=check.superview
                        }
                        marks.append(result + (parent == nil ? "" : "@\(depth)"))
                    }
                    button.accessibilityValue = "hit=\(marks.joined(separator:",")) area=\(Int(box.minX)),\(Int(box.minY)),\(Int(box.width)),\(Int(box.height))"
                } else { views.append(contentsOf:view.subviews) }
            }
        }
    }

    @MainActor static var counterObserver: ((Bool)->Void)?
    @MainActor static var speechObserver: ((String)->Void)?
    @MainActor static func recordSpeechProof(_ value:String) { InterfaceDemo.speechObserver?(value) }
    static func movieFixture() async throws -> URL { preconditionFailure("Media probe forbidden") }
    static func simulatorPack(in location:MediaPaths) throws -> URL { preconditionFailure("Import probe forbidden") }
    static func renderProof() async throws -> MediaPaths { preconditionFailure("Media probe forbidden") }
    static func samePixels(_ png:Data,reference:URL) throws -> Bool { preconditionFailure("Image probe forbidden") }
}
#endif

#if DEBUG && targetEnvironment(simulator)
/// All content is created from these fixed colors in this launch's isolated
/// directory. The UI tests never open the photo library or export an image.
extension InterfaceDemo {
    @MainActor private static var firstGuide = true
    @MainActor static func failFirstGuide() -> Bool {
        guard firstGuide, ProcessInfo.processInfo.arguments.contains("-RetryNavigationGuide") else { return false }
        firstGuide=false
        return true
    }
    @MainActor private static var firstPlate = true
    @MainActor static func failFirstPlate() -> Bool {
        guard firstPlate, ProcessInfo.processInfo.arguments.contains("-RetryNavigationPlate") else { return false }
        firstPlate=false
        return true
    }

    @MainActor static func atlas(movie:URL?=nil) -> ClassicSkin {
        precondition(movie==nil)
        if ProcessInfo.processInfo.arguments.contains("-NeutralAudio8") {
            do { return ClassicSkin(theme:try sample().story.theme,media:nil) }
            catch { preconditionFailure("Invalid text-only sample") }
        }
        guard let paths=simulatorPaths else { preconditionFailure("isolated profile required") }
        let flags=ProcessInfo.processInfo.arguments
        let surface=paths.packaged
        var sprites=[String:String]()
        let blue=UIColor(red:0.13,green:0.18,blue:0.28,alpha:1)
        let dark=UIColor(red:0.07,green:0.085,blue:0.15,alpha:1)
        let palette:[UIColor]=[blue,.gray,.brown]
        do {
            func sheet(_ key:String,_ width:Int,_ height:Int,_ colors:[UIColor]) throws {
                precondition(width>0 && width<=3072 && height>0 && height<=1000 && !colors.isEmpty)
                let group=key.hasPrefix("plate_") ? "Art/UI/Pages/":"Art/"
                let path=group+key+".png"
                let url=surface.appendingPathComponent(path)
                try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
                let format=UIGraphicsImageRendererFormat()
                format.opaque=true
                format.scale=1
                let data=UIGraphicsImageRenderer(size:CGSize(width:width,height:height),format:format).pngData { context in
                    let tile=CGFloat(width)/CGFloat(colors.count)
                    for (i,color) in colors.enumerated() {
                        color.setFill()
                        context.fill(CGRect(x:CGFloat(i)*tile,y:0,width:tile,height:CGFloat(height)))
                    }
                }
                try data.write(to:url,options:.atomic)
                sprites[key]=path
            }
            try sheet("new",2088,56,palette)
            try sheet("blue",656,32,[.lightGray,.systemBlue,.blue,.darkGray])
            try sheet("dialogue",1280,720,[blue])
            try sheet("selBody",992,56,[blue])
            try sheet("settings1",1280,720,[dark,.systemTeal,dark])
            try sheet("settings2",1280,720,[blue,.systemIndigo,blue])
            try sheet("manual",1488,56,palette)
            try sheet("guideSheet",1600,800,[blue,.systemTeal,.systemIndigo,dark])
            try sheet("plate_guideSheet",1600,800,[dark,.systemIndigo,.systemTeal,blue])
            try sheet("deskHelp",1280,720,[dark,.systemIndigo,blue])
            try sheet("plate_deskHelp",1280,720,[dark,.systemTeal,dark])
            try sheet("aboutSheet",356,200,[.systemGray5])
            try sheet("aboutClose",240,24,palette)
            try sheet("hintText_settings-music",352,32,[blue])
            try sheet("hintControl_settings-music",512,48,[dark])
            try sheet("readerOpacity",320,28,[.lightGray,.blue,.cyan,.darkGray])
            try sheet("readerWindow",320,32,[.lightGray,.blue,.cyan,.darkGray])
            try sheet("liveThumb",56,16,[.systemYellow])
            for id in ["livePlate","liveBorder","liveControls"] {try sheet(id,326,24,[dark,blue,dark])}
            for group in 1...3 {
                try sheet("tabGroup\(group)",96,120,[blue,.gray,.brown,.systemIndigo])
                try sheet("frameGroup\(group)",160,360,[dark])
            }
            for fixed in [false,true] {
                for edge in ReaderEdge.allCases {
                    try sheet(edge.key(pinned:fixed),edge.vertical ? 72:480,edge.vertical ? 288:24,palette)
                }
            }
            for i in 1...5 {
                try sheet("speedSample\(i)",275,184,[i%2==0 ? .systemIndigo:.systemTeal])
            }
            try sheet("extras",1280,720,[dark])
            try sheet("library",1280,720,[blue])
            try sheet("captain",150,150,[.systemTeal])
            try sheet("river",201,113,[.systemIndigo])
            for key in ["load","config","exit","additional","chronicle"] {sprites[key]=sprites["new"]}
            if flags.contains("-GalleryNavigation") {
                try sheet("galleryPending",1280,720,[dark])
                try sheet("testHarbor",198,46,[blue])
                for i in 0..<20 {
                    try sheet("galleryClosed_\(i)",199,112,[dark])
                    try sheet("galleryCounter_\(i)",199,28,[blue])
                }
            }
            if flags.contains("-ShortNavigation") {
                // This viewport fits only one rail. A panoramic title leaves a
                // wider picture above it than beside it, forcing the row path.
                try sheet("title",480,200,[dark,blue,.systemTeal])
            } else if flags.contains("-TitleNavigation") {sprites["title"]=sprites["settings1"]}
            // All access is limited to the same per-session synthetic atlas.
            let route = ProcessInfo.processInfo.environment["PORTRAIT_ROUTE"] ?? ""
            if flags.contains("-R8Views") {
                try sheet("sampleStaffTile",768,240,[blue,.systemBlue,.brown])
                try sheet("sampleStaffBack",456,56,palette)
                try sheet("sampleStaffEntry",3072,94,palette)
                sprites["sampleHintTile"]=sprites["sampleStaffTile"]
                sprites["sampleStaffExit"]=sprites["sampleStaffBack"]
                if flags.contains("-ExtrasTips8") {
                    sprites["chronicleTips"]=sprites["settings1"]
                    sprites["chronicleTipsActive"]=sprites["settings2"]
                }
            }
            if flags.contains("-R8Intro") || flags.contains("-R8Staff") {
                for key in ["splash1","splash2","splash3","roll8"] {
                    if key.hasPrefix("splash") && !flags.contains("-R8Intro") { continue }
                    try sheet(key,1280,720,[dark,.systemBlue,blue])
                    try sheet("plate_"+key,1280,720,[dark,.systemIndigo,blue])
                }
            }
            if flags.contains("-ThirdNavigation") {
                try sheet("readerSceneReturn",320,32,[.lightGray,.blue,.cyan,.darkGray])
            }
            let loaded=try sample().story.theme
            var theme=ThemeSpec(style:"original",titleArt:nil,messageArt:nil,slotArt:nil,
                                stripArt:nil,choiceArt:nil,titleBgm:nil,menu:nil,sprites:sprites,
                                backdrops:["guided","index"].contains(route) ? ["Art/settings1.png"] : [],
                                tracks:flags.contains("-R8Views") ? ["b0","b1"]:[])
            theme.mobileInterface=loaded?.mobileInterface
            theme.readerFeatures=loaded?.readerFeatures
            theme.guide=[GuidePage(title:"观测台",body:"轻点画面继续。")]
            theme.pictureText=["deskHelp":PictureText(background:"plate_deskHelp",width:1280,height:720,lines:[])]
            if !flags.contains("-UnmappedNavigationGuide") {
                theme.pictureText?["guideSheet"]=PictureText(background:"plate_guideSheet",width:800,height:400,lines:[])
            }
            theme.settingsHelp=[
                SettingsHint(section:0,key:"settings-music",title:"音乐",body:"调整音量。"),
                SettingsHint(section:4,key:"graphicEffect",title:"显示",body:"控制画面效果。")
            ]
            theme.controls=loaded?.controls
            theme.pictures=loaded?.pictures ?? [
                PicturePlate(bg:"Art/settings1.png",layers:nil,details:[
                    .init(layers:[ArtLayer(path:"Art/captain.png")],dim:true),
                    .init(layers:[ArtLayer(path:"Art/river.png")],dim:false)]),
                PicturePlate(bg:"Art/settings2.png",layers:nil)]
            theme.pictureIndex=loaded?.pictureIndex ?? ["Art/settings1.png":"Art/river.png"]
            theme.creditPages=["settings1","settings2"]
            let first=PortraitSet.Piece(name:"蓝",path:"Art/settings1.png")
            let second=PortraitSet.Piece(name:"绿",path:"Art/settings2.png",preview:"Art/captain.png")
            theme.cast=[PortraitSet(name:"观测台",poses:[first,second],faces:[second])]
            if flags.contains("-ThirdNavigation") { theme.mobileInterface="third" }
            if flags.contains("-R8Intro") || flags.contains("-R8Staff") {
                for key in ["splash1","splash2","splash3","roll8"] where sprites[key] != nil {
                    let line=PictureText.Line(box:[280,280,720,140],zh:"观测记录",ja:"観測記録",size:48,ink:.ivory,centered:true)
                    theme.pictureText?[key]=PictureText(background:"plate_"+key,width:1280,height:720,lines:[line])
                }
                theme.creditPages=["roll8"]
            }
            if flags.contains("-R8Views") {
                theme.staffMenu=StaffMenuSpec(
                    music:"b1",entry:"sampleStaffEntry",background:"extras",
                    back:"sampleStaffBack",exit:"sampleStaffExit",rows:[2],items:[
                        .init(kind:.message,button:"sampleStaffTile",page:"settings1",x:376,y:112),
                        .init(kind:.hint,button:"sampleHintTile",page:"settings2",x:648,y:112)
                    ])
                precondition(theme.staffMenu?.valid(sprites:sprites,tracks:theme.tracks ?? []) == true)
                if flags.contains("-ExtrasTips8") {
                    theme.controls=try JSONDecoder().decode(ControlAtlas.self,
                        from:Data(#"{"cells":{},"tipsReturn":[1100,10,1260,72]}"#.utf8))
                    theme.pictureText?["chronicleTips"]=PictureText(background:"plate_deskHelp",
                                                                    width:1280,height:720,lines:[])
                    theme.pictureNotes=["settings1":PictureNote(zh:"说明 A",ja:"説明 B",byline:"C")]
                    precondition(PictureNote.valid(theme.pictureNotes,theme:theme))
                }
                let ornament=PortraitSet.Piece(name:first.name+"·饰物",path:second.path)
                theme.cast=[PortraitSet(name:"海港",poses:[first,second,ornament],faces:[second]),
                            PortraitSet(name:"渡口",poses:[second],faces:[first,second])]
                if ["guided","index"].contains(route) {
                    theme.backdropLabels=["Neutral BG"]
                    if route=="guided" {
                        let point=ControlAtlas.Position(actorIndex:0,poseIndex:0)
                        var control=ControlAtlas(cells:[:])
                        control.standing=[.init(normal:[point],large:[point])]
                        control.standingBackgrounds=[[0]]
                        theme.controls=control
                    } else {
                        theme.cast=nil
                        theme.mobileInterface="third"
                        theme.sharedGalleryFlags=[60120]
                        let pose=PortraitAtlas.Pose(body:0,alternate:nil,faces:[0],sheets:[0],retained:nil,scripted:nil)
                        let variant=PortraitAtlas.Variant(poses:[pose],sheets:[0,0])
                        let atlas=PortraitAtlas(planes:["Art/settings1.png"],sheets:[[0,0]],home:[0,0],backgrounds:[0],
                            groups:[.init(name:"Neutral",variants:[variant,variant])],standby:0,displayFlag:60120)
                        theme.portraitAtlas=atlas
                        precondition(atlas.valid(in:theme))
                    }
                }
            }
            precondition(PictureText.valid(theme.pictureText,sprites:sprites))

            return ClassicSkin(theme:theme,media:paths)
        } catch { preconditionFailure("Neutral atlas setup failed") }
    }
}
#endif

#if DEBUG && targetEnvironment(simulator)
extension InterfaceDemo {
    @MainActor private static var failedOnce=Set<String>()
    @MainActor static func firstCardFailure(_ key:String) -> Bool {
        let args=ProcessInfo.processInfo.arguments
        guard args.contains("-R8Retry") else { return false }
        let card=args.contains("-R8Intro") ? "splash1":"roll8"
        guard key==card || key=="plate_"+card else { return false }
        return failedOnce.insert(key).inserted
    }
}
#endif

#if DEBUG && os(iOS) && targetEnvironment(simulator)
import AVFoundation

extension InterfaceDemo {
    static func prepareSpeechProof(in paths:MediaPaths) throws {
        let process=ProcessInfo.processInfo
        let flags=process.arguments
        guard let arg=flags.firstIndex(of:"-SpeechLocalMandarin"), arg+1<flags.count,
              flags[arg+1]=="NO", flags.contains("-SessionCheck"), flags.contains("-VoiceProof"),
              flags.contains("-NeutralAudio8"), !flags.contains("-UITestDemo"),
              let token=process.environment["FAIRIES_SIMULATOR_PROFILE"],
              let id=UUID(uuidString:token) else { throw ReaderError.empty }
        let temporary=FileManager.default.temporaryDirectory
        let stage=temporary.appendingPathComponent(id.uuidString,isDirectory:true)
        let destination=stage.appendingPathComponent("Empty",isDirectory:true)
        guard paths.packaged.standardizedFileURL.path==destination.standardizedFileURL.path else {
            throw ReaderError.empty
        }
        // Audio never comes from the app bundle or from a personal library.
        // Each input has one frequency and a short fade at both ends.
        let items:[(String,Double)]=[
            ("BGM/b0",241), ("SE/effect-check",730), ("SE/master-check",571),
            ("SE/library-check",349), ("SE/sample-check",613),
            ("Voice/ja/digit",483), ("Voice/zh/digit",694)
        ]
        for (name,hz) in items {
            let url=destination.appendingPathComponent(name+".m4a")
            try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
            let rate=24000
            let format:[String:Any]=[
                AVFormatIDKey:kAudioFormatMPEG4AAC, AVSampleRateKey:rate,
                AVNumberOfChannelsKey:1, AVEncoderBitRateKey:64000
            ]
            let signal=try AVAudioFile(forWriting:url,settings:format)
            let frames=rate*16
            guard let block=AVAudioPCMBuffer(pcmFormat:signal.processingFormat,frameCapacity:4096),
                  let samples=block.floatChannelData?[0] else { throw ReaderError.empty }
            for offset in stride(from:0,to:frames,by:4096) {
                let count=min(4096,frames-offset)
                block.frameLength=AVAudioFrameCount(count)
                for sample in 0..<count {
                    let pos=offset+sample
                    let window=min(1.0,Double(min(pos,frames-1-pos))/256.0)
                    samples[sample]=Float(0.08*window*sin(2.0*Double.pi*hz*Double(pos)/Double(rate)))
                }
                try signal.write(from:block)
            }
        }
        if flags.contains("-ShortTake137") {
            // This temporary profile is new for this single test. Empty should be
            // skipped, broken should be refused, then packaged zh must still sound.
            let docs=stage.appendingPathComponent("Documents",isDirectory:true)
            guard paths.documents.standardizedFileURL.path == docs.standardizedFileURL.path,
                  paths.installed.isEmpty,paths.usesFolder else { throw ReaderError.empty }
            let key="Voice/zh/digit.m4a"
            let zero=docs.appendingPathComponent("Content/"+key)
            let bad=docs.appendingPathComponent(key)
            let good=destination.appendingPathComponent(key)
            for url in [zero,bad] {
                try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
            }
            try Data().write(to:zero,options:.withoutOverwriting)
            try Data("invalid-m4a".utf8).write(to:bad,options:.withoutOverwriting)
            let takes=paths.clips("digit",preferred:.zh,allowJapaneseFallback:false)
            let sample=try AVAudioFile(forReading:good)
            guard takes.map({$0.url.resolvingSymlinksInPath().path}) ==
                    [bad,good].map({$0.resolvingSymlinksInPath().path}),
                  takes.allSatisfy({$0.language == .zh}),
                  (try? AVAudioFile(forReading:bad)) == nil,
                  (try? AVAudioPlayer(contentsOf:bad)) == nil,
                  sample.length > 0, sample.length <= 2_097_152,
                  sample.processingFormat.channelCount==1,
                  sample.processingFormat.commonFormat == .pcmFormatFloat32,
                  !sample.processingFormat.isInterleaved else { throw ReaderError.empty }
        }
    }
}
#endif
