import Foundation

/// Five deliberately short, unvoiced lines. The app reads these through the
/// regular StoryIndex, route resolver, settings and per-session disk journal.
enum InterfaceDemo {
    static let data = Data(#"""
    {
      "id":"neutral.ui.sample", "title":"云台观测", "start":"station",
      "theme":{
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
            {"id":"a","zh":"清晨到站。","ja":"早朝、駅に着いた。",
             "rubyJa":[{"start":0,"length":2,"reading":"そうちょう"}]},
            {"id":"b","zh":"钟表校准。","place":"钟楼"},
            {"id":"c","zh":"请选择观测塔。"},
            {"id":"n","zh":"北塔见日出。"},
            {"id":"s","zh":"南塔见海面。"}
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
