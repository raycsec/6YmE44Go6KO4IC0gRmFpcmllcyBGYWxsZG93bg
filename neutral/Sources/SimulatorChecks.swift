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
    @MainActor static func recordSpeechProof(_ value:String) { preconditionFailure("Media probe forbidden") }
    static func prepareSpeechProof(in paths:MediaPaths) throws { preconditionFailure("Media probe forbidden") }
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
let guide137 = route=="guided137" && flags.contains("-R8Views")
            if guide137 {
                let format=UIGraphicsImageRendererFormat()
                format.scale=1
                format.opaque=false
                format.preferredRange = .standard
                let rect=CGRect(x:0,y:0,width:1280,height:720)
                let body=CGRect(x:494,y:271,width:292,height:374)
                let face=CGRect(x:538,y:59,width:204,height:191)
                let surface137=UIGraphicsImageRenderer(size:rect.size,format:format)
                for i in 0..<30 {sprites[GP137.chip(i)]=sprites["settings1"]}
                let tags=GP137.backgrounds+GP137.cast.flatMap { actor in
                    (actor.poses + actor.faces).map { $0.name }
                }
                for tag in tags {
                    guard let ink=GP137Ink.ink(tag) else {preconditionFailure("neutral color")}
                    let fill=UIColor(red:CGFloat(ink.r)/255,green:CGFloat(ink.g)/255,blue:CGFloat(ink.b)/255,alpha:1)
                    let mark=tag.hasPrefix("F") ? face : tag.hasPrefix("P") ? body : rect
                    let bytes=surface137.pngData { c in
                        fill.setFill()
                        c.fill(mark)
                    }
                    try bytes.write(to:surface.appendingPathComponent(GP137.file(tag)),options:.atomic)
                }
            }
            let indexAudit = ["indexAudit","indexRetry"].contains(route)
            if indexAudit {
                for (i,key) in (IndexProbeAtlas.scenery + IndexProbeAtlas.planeNames).enumerated() {
                    let swatch = UIColor(hue:CGFloat(i)/192.0,saturation:0.45,brightness:0.64,alpha:1)
                    // Left-slot composition shifts the first expression 320 source pixels left.
                    // Keep the center swatch inside the 1280 by 720 canvas.
                    let width = key=="indexPiece0" ? 640 : 160
                    try sheet(key,width,90,[blue,swatch,dark])
                }
            }
            let loaded=try sample().story.theme
            var theme=ThemeSpec(style:"original",titleArt:nil,messageArt:nil,slotArt:nil,
                                stripArt:nil,choiceArt:nil,titleBgm:nil,menu:nil,sprites:sprites,
                                backdrops:guide137 ? GP137.backdrops : (indexAudit ? IndexProbeAtlas.backdropPaths : (["guided","index"].contains(route) ? ["Art/settings1.png"] : [])),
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
            if guide137 {
                theme.cast=GP137.cast
                theme.controls=GP137.control
                theme.backdropLabels=GP137.backgrounds
                theme.centreFront=true
                theme.standingShift=0.25
                precondition(theme.controls?.valid(in:theme)==true)
            }
            if indexAudit {
                theme.cast=nil
                theme.mobileInterface="third"
                theme.backdropLabels=IndexProbeAtlas.scenery
                theme.sharedGalleryFlags=[IndexProbeAtlas.toggle]
                let bank=IndexProbeAtlas.make()
                theme.portraitAtlas=bank
                precondition(bank.valid(in:theme))
                let options=try sample().story.catalogueSwitches
                precondition(options.contains {
                    $0.flag==bank.displayFlag
                })
            }
            precondition(PictureText.valid(theme.pictureText,sprites:sprites))

            return ClassicSkin(theme:theme,media:paths)
        } catch { preconditionFailure("Neutral atlas setup failed") }
    }
}

// Shared by the offline Swift probe and the opt-in neutral simulator projection.
private enum GP137 {
    static let backgrounds = ["B0","B1"]
    static let backdrops = backgrounds.map(file)
    static func file(_ id: String) -> String { "Art/G137"+id+".png" }
    static func body(_ group: Int, _ pose: Int) -> String { "P\(group)X\(pose)" }
    static func face(_ group: Int, _ index: Int) -> String { "F\(group)X\(index)" }
    static func chip(_ group:Int)->String { "standingGroup_\(group)" }
    static var cast: [PortraitSet] {
        (0..<30).map { i in
            let poses = (0..<5).map { j -> PortraitSet.Piece in
                let id = body(i,j)
                return .init(name:id,path:file(id))
            }
            let faces = (0..<2).map { j -> PortraitSet.Piece in
                let id = face(i,j)
                return .init(name:id,path:file(id))
            }
            return PortraitSet(name:"A\(i)",poses:poses,faces:faces)
        }
    }
    static var control: ControlAtlas {
        var value=ControlAtlas(cells: Dictionary(uniqueKeysWithValues:(0..<30).map { (chip($0),1) }))
        value.standing = (0..<30).map { i in
            let base = (0..<3).map { ControlAtlas.Position(actorIndex:i,poseIndex:$0) }
            let close = i==29 ? [] : [ControlAtlas.Position(actorIndex:i,poseIndex:4)]
            return .init(normal:base,large:close)
        }
        value.standingHair=(0..<30).map { .init(actorIndex:$0,poseIndex:0,hairPoseIndex:3) }
        value.standingExpressions=(0..<30).map { _ in [1,0] }
        value.standingBackgrounds=[[1],[0]]
        value.posePageSize=2
        value.expressionPageSize=1
        return value
    }
}
// RGB markers for a disposable neutral chart. No photo, asset or label lookup.
private enum GP137Ink {
    struct RGB:Equatable,Hashable {
        let r,g,b:Int
        init(_ r:Int,_ g:Int,_ b:Int) {self.r=r; self.g=g; self.b=b}
        func near(_ u:RGB) -> Bool {
            max(abs(r-u.r),abs(g-u.g),abs(b-u.b)) <= 12
        }
    }
    static func ink(_ name:String) -> RGB? {
        if name=="B0" {return .init(18,50,215)}
        if name=="B1" {return .init(229,207,6)}
        let fields=name.dropFirst().split(separator:"X")
        guard fields.count==2,let actor=Int(fields[0]),(0..<30).contains(actor),
              let n=Int(fields[1]),(0..<5).contains(n) else {return nil}
        if name.hasPrefix("P") {return .init(74+41*(actor%5),33+38*(actor/5),40+42*n)}
        if name.hasPrefix("F") && n<2 {return n==0 ? .init(13,231,184):.init(196,25,240)}
        return nil
    }
    static func covers(_ pixels:[UInt8],_ ink:RGB,threshold:Int)->Bool {
        guard !pixels.isEmpty,pixels.count%4==0,threshold>0 else {return false}
        var count=0
        for i in stride(from:0,to:pixels.count,by:4) {
            if pixels[i+3]>242 && ink.near(.init(Int(pixels[i]),Int(pixels[i+1]),Int(pixels[i+2]))) {
                count+=1
                if count>=threshold {return true}
            }
        }
        return false
    }
}


// The host and the simulator build exactly the same neutral indices.
// All files are coloured rectangles drawn in a disposable simulator profile.
enum IndexProbeAtlas {
    static let count = 65
    static let toggle = 9993
    static let planeNames = (0..<121).map { "indexPiece\($0)" }
    static let scenery = (0..<count).map { "indexScene\($0)" }
    static let backdropPaths = scenery.map { "Art/\($0).png" }

    static func make() -> PortraitAtlas {
        let planes = ["Art/settings1.png", "Art/settings2.png"] +
            planeNames.map { "Art/\($0).png" }
        let common = PortraitAtlas.Pose(body:0, alternate:1, faces:Array(2..<86),
            sheets:[4,5,6], retained:Array(86..<111), scripted:Array(111..<123))
        let clear = PortraitAtlas.Pose(body:1, alternate:0, faces:Array(2..<82),
            sheets:[4,5,6], retained:nil, scripted:nil, clearActions:[80,81,82,83])
        let short = PortraitAtlas.Pose(body:0, alternate:1, faces:[2,3,4],
            sheets:[4], retained:nil, scripted:nil)
        let standard = PortraitAtlas.Variant(
            poses:[common,clear] + Array(repeating:short,count:8), sheets:[2,3])
        let alternate = PortraitAtlas.Variant(
            poses:[short,common] + Array(repeating:clear,count:8), sheets:[3,2])
        let groups = (0..<10).map {
            PortraitAtlas.Group(name:"G\($0+1)", variants:[standard,alternate])
        }
        return PortraitAtlas(planes:planes, sheets:Array(repeating:[0,1], count:10),
            home:[0,1], backgrounds:[7,8,9], groups:groups, standby:0, displayFlag:toggle)
    }
}
#endif
