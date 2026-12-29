import Foundation

enum InterfaceDemo {
    static let data=Data(#"""
    {"flow":{"code":[{"line":"a"},{"line":"b"},{"line":"c"},{"choices":[{"label":"北塔","target":4},{"label":"南塔","target":6}],"stopKey":901},{"line":"n"},{"end":true},{"line":"s"},{"end":true}],"entries":{"station":0},"start":0},"id":"neutral.audio.eight","scenes":[{"id":"station","lines":[{"id":"a","ja":"早朝、駅に着いた。","name":"守钟人","rubyJa":[{"length":2,"reading":"そうちょう","start":0}],"voice":"digit","voiceChannel":1,"zh":"清晨到站。"},{"id":"b","ja":"テスト","place":"钟楼","zh":"测试"},{"id":"c","zh":"请选择观测塔。"},{"id":"n","zh":"北塔见日出。"},{"id":"s","zh":"南塔见海面。"}],"routes":[{"choices":{"901":0},"count":4,"detail":"NORTH","flags":{},"id":"catalog-north","title":"北塔"},{"choices":{"901":1},"count":4,"detail":"SOUTH","flags":{},"id":"catalog-south","title":"南塔"}],"title":"双塔观测"}],"start":"station","theme":{"listening":[{"key":"library-check","kind":"startup","ms":16000,"title":"示例"},{"key":"effect-check","kind":"effect","ms":16000,"title":"测试音效"},{"key":"sample-check","kind":"sample","ms":16000,"sampleChannel":1,"title":"守钟人"},{"key":"master-check","kind":"startup","ms":16000,"title":"测试音量"}],"readerFeatures":{"independentConfirmations":{"load":true,"quickLoad":true,"quickSave":true,"save":true},"messageWindowKeys":true,"resumeAfterChoice":{"automatic":false,"skip":false}},"sampleEffect":"effect-check","style":"original","titleBgm":"b0","tracks":["b0"],"voicePreview":"master-check"},"title":"云台观测"}
    """#.utf8)
    static func sample(requests:Bool=false) throws -> StoryIndex {
        guard !requests else { throw ReaderError.empty }
        return try StoryIndex(story:JSONDecoder().decode(Story.self,from:data),chineseClips:["digit"])
    }
}
