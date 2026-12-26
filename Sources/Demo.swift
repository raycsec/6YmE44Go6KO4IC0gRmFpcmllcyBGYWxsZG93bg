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
