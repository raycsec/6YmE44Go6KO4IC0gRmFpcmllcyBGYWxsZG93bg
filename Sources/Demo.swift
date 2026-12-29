import Foundation

/// Five deliberately short, unvoiced lines. The app reads these through the
/// regular StoryIndex, route resolver, settings and per-session disk journal.
enum InterfaceDemo {
    static let data = Data(#"""
    {
      "id":"neutral.ui.sample", "title":"云台观测", "start":"station",
      "canvas":{"width":257,"height":149},
      "theme":{"sprites":{"page2":"Art/UI/Pages/page2.png","plate_page2":"Art/UI/Pages/plate_page2.png","page10":"Art/UI/Pages/page10.png","plate_page10":"Art/UI/Pages/plate_page10.png"},"pictureText":{"page2":{"background":"plate_page2","width":257,"height":149,"lines":[{"box":[8,9,150,32],"zh":"观测","ja":"観測","size":14,"ink":"white"}]},"page10":{"background":"plate_page10","width":257,"height":149,"lines":[{"box":[8,9,150,32],"zh":"观测","ja":"観測","size":14,"ink":"white"}]}},
        "style":"original", "mobileInterface":"third",
        "readerFeatures":{
          "messageWindowKeys":true,
          "independentConfirmations":{"save":true,"load":true,"quickSave":true,"quickLoad":true},
          "resumeAfterChoice":{"automatic":false,"skip":false}
        }
      },
      "scenes":[
        {
          "id":"station", "title":"双塔观测",
          "routes":[
            {"id":"catalog-north","title":"北塔","detail":"NORTH","count":4,"flags":{},"choices":{"901":0}},
            {"id":"catalog-south","title":"南塔","detail":"SOUTH","count":4,"flags":{},"choices":{"901":1}}
          ],
          "lines":[
            {"bg":"Art/field.grd","layers":[{"path":"Art/glass.grd","x":-19,"y":11},{"path":"Art/badge.grd","x":33,"y":45},{"path":"Art/glass.grd","x":229,"y":122}],"id":"a","zh":"清晨到站。","ja":"早朝、駅に着いた。",
             "rubyJa":[{"start":0,"length":2,"reading":"そうちょう"}]},
            {"bg":"Art/field.grd","layers":[{"path":"Art/glass.grd","x":-19,"y":11},{"path":"Art/badge.grd","x":33,"y":45},{"path":"Art/glass.grd","x":229,"y":122}],"id":"b","zh":"钟表校准。","place":"钟楼"},
            {"bg":"Art/field.grd","layers":[{"path":"Art/glass.grd","x":-19,"y":11},{"path":"Art/badge.grd","x":33,"y":45},{"path":"Art/glass.grd","x":229,"y":122}],"id":"c","zh":"请选择观测塔。"},
            {"bg":"Art/field.grd","layers":[{"path":"Art/glass.grd","x":-19,"y":11},{"path":"Art/badge.grd","x":33,"y":45},{"path":"Art/glass.grd","x":229,"y":122}],"id":"n","zh":"北塔见日出。"},
            {"bg":"Art/field.grd","layers":[{"path":"Art/glass.grd","x":-19,"y":11},{"path":"Art/badge.grd","x":33,"y":45},{"path":"Art/glass.grd","x":229,"y":122}],"id":"s","zh":"南塔见海面。"}
          ]
        }
      ],
      "flow":{
        "start":0,"entries":{"station":0},
        "code":[
          {"line":"a"},{"line":"b"},{"line":"c"},
          {"stopKey":901,"choices":[{"label":"北塔","target":4},{"label":"南塔","target":6}]},
          {"line":"n"},{"end":true},{"line":"s"},{"end":true}
        ]
      }
    }
    """#.utf8)

    static func sample(requests:Bool = ProcessInfo.processInfo.arguments.contains("-RequestCheck")) throws -> StoryIndex {
        var bytes=data
        #if DEBUG && targetEnvironment(simulator)
        bytes=try CatalogData.make(bytes,arguments:ProcessInfo.processInfo.arguments)
        #endif
        if requests {
            // Deliberately absent files. This variant only tests the dispatch
            // and reporting path for a missing recording, without sound.
            var text=String(decoding:bytes,as:UTF8.self)
            text=text.replacingOccurrences(of:#""id":"a","zh""#,
                                           with:#""id":"a","name":"甲","voice":"probeA","zh""#)
            text=text.replacingOccurrences(of:#""id":"b","zh""#,
                                           with:#""id":"b","name":"乙","voice":"probeB","zh""#)
            bytes=Data(text.utf8)
        }
        return try StoryIndex(story: JSONDecoder().decode(Story.self,from:bytes))
    }
}

#if DEBUG && targetEnvironment(simulator)
enum CatalogData {
    enum Invalid: Error { case batch, unknown, malformed }
    static let batches: [[String]]=[["aboutSheet","chronicleTips","deskHelp","guideSheet"],["splash1","splash2","splash3"],["credit2","credit3","credit4","credit5","credit6","credit7","credit8"],["credit9","credit10","credit11","credit12","credit13","credit14"],["staff01","staff02","staff03","staff04","staff05","staff06","staff07"],["staff08","staff09","staff10","staff11","staff12","staff13","staff14"],["staffMenuPage_0","staffMenuPage_1","staffMenuPage_2","staffMenuPage_3","staffMenuPage_4","staffMenuPage_5","staffMenuPage_6"]]
    static func code(_ arguments:[String]) throws -> Int? {
        let flags=arguments.filter { $0.hasPrefix("-CatalogProof") }
        guard let flag=flags.first else { return nil }
        guard flags.count==1,let value=Int(flag.dropFirst("-CatalogProof".count)),
              (1...10).contains(value),flag=="-CatalogProof\(value)" else { throw Invalid.batch }
        return value
    }
    static func names(_ code:Int) throws -> [String] {
        if batches.indices.contains(code-1) { return batches[code-1] }
        if code==8 { return ["deskHelp","guideSheet"] }
        if code==9 || code==10 { return ["deskHelp"] }
        throw Invalid.unknown
    }
    static func make(_ data:Data,arguments:[String]) throws -> Data {
        guard let code=try code(arguments) else { return data }
        guard var root=try JSONSerialization.jsonObject(with:data) as? [String:Any],
              var theme=root["theme"] as? [String:Any],
              let stock=theme["sprites"] as? [String:String],
              let pages=theme["pictureText"] as? [String:[String:Any]]
        else { throw Invalid.malformed }
        let names=try names(code)
        var files=[String:String](),editions=[String:[String:Any]]()
        for (index,key) in names.enumerated() {
            let base=index%2==0 ? "page2":"page10"
            guard var entry=pages[base],let raw=stock[base],let bare=stock["plate_"+base],
                  raw=="Art/UI/Pages/"+base+".png",bare=="Art/UI/Pages/plate_"+base+".png",
                  files[key]==nil else {throw Invalid.malformed}
            files[key]=raw
            files["plate_"+key]=bare
            entry["background"]="plate_"+key
            if code==1 && key=="chronicleTips" {
                // The existing 74x68 GRD leaves a wide, independently tappable
                // margin on both form factors even with all rails removed.
                files[key]="Art/badge.grd"
            }
            editions[key]=entry
        }
        theme["sprites"]=files
        theme["pictureText"]=editions
        root["theme"]=theme
        return try JSONSerialization.data(withJSONObject:root,options:.sortedKeys)
    }
}
// Only the disposable photo fixture consults this input provider. A blank
// original forces a failed picture. A missing plate alone exposes raw fallback.
actor CatalogUnavailableInput {
    static let instance=CatalogUnavailableInput(arguments:ProcessInfo.processInfo.arguments)
    private var missing:Set<String>
    init(arguments:[String]) {
        switch try? CatalogData.code(arguments) {
        case 9: missing=["plate_deskHelp"]
        case 10: missing=["plate_deskHelp","deskHelp"]
        default: missing=[]
        }
    }
    func take(_ name:String)->Bool { missing.remove(name) != nil }
}
#endif
