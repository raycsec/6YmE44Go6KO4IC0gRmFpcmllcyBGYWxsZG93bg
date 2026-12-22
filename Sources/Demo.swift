import Foundation

/// Deterministic, original interface sample. Only used with the explicit -UITestDemo launch argument.
enum InterfaceDemo {
    static var data: Data {
        let json = #"""
        {
          "id": "local.fairies.sample",
          "title": "港湾的钟声",
          "subtitle": "FAIRIES",
          "start": "demo-a",
          "theme":{"style":"default","recalls":[
            {"id":"morning","number":1,"group":"海港","chapters":["demo-b","demo-c"],"flags":{"7":1}},
            {"id":"clock","number":2,"group":"海港","chapters":["demo-a"],"flags":{"7":0}}
          ]},
          "scenes": [
            {
              "id": "demo-a", "title": "停在清晨的钟",
              "lines": [
                { "id": "a.1", "name": "守钟人", "nameJa": "時計守", "place": "北塔 · 回廊",
                  "zh": "听见了吗？风从海上来，吹动了那只停了三年的钟。",
                  "ja": "聞こえた？　海からの風が、三年も止まっていたあの時計を動かしたんだ。" },
                { "id": "a.2", "place": "北塔 · 回廊",
                  "zh": "铜质指针微微一颤。塔下，一盏接一盏的街灯熄灭了。",
                  "ja": "真鍮の針がかすかに震えた。塔の下では、街灯が一つ、また一つと消えていった。" },
                { "id": "a.3", "name": "守钟人", "nameJa": "時計守", "place": "北塔 · 回廊",
                  "zh": "天快亮了。你想去哪里看日出？", "ja": "もうすぐ夜が明ける。どこで朝日を見たい？" }
              ],
              "choices": [
                { "label": "沿着石阶登上塔顶", "target": "demo-b" },
                { "label": "去海边等第一艘渡船", "target": "demo-c" }
              ]
            },
            {
              "id": "demo-b", "title": "塔尖上的风",
              "lines": [
                { "id": "b.1", "place": "北塔 · 塔顶", "zh": "第一缕阳光照在风向标上。我们站得那么高，影子落在遥远的屋顶。", "ja": "朝一番の光が風見鶏を照らす。こんなに高くまで登ったから、影は遠い屋根まで伸びていた。" }
              ]
            },
            {
              "id": "demo-c", "title": "晨渡",
              "lines": [
                { "id": "c.1", "place": "海边 · 码头", "zh": "摆渡人收起缆绳。远处的塔顶传来新的一声钟响。", "ja": "渡し守が綱を解く。遠くの塔から、また鐘の音がした。" }
              ]
            }
          ]
        }
        """#
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-RenderProof") {
            return Data(json.replacingOccurrences(of:#""id": "a.1""#,
                with:#""id": "a.1", "bg": "Art/base.png", "layers": [{"path":"Art/overlay.png","x":-200,"y":0}]"#).utf8)
        }
        if ProcessInfo.processInfo.arguments.contains("-LongTextCheck") {
            let paragraph = String(repeating:"海风从塔楼的一侧穿过，吹动了铜质指针。", count:3) + "这是最后一行。"
            let fixture = json.replacingOccurrences(of:"听见了吗？风从海上来，吹动了那只停了三年的钟。",with:paragraph)
                .replacingOccurrences(of:#""id": "a.1""#, with:#""id": "a.1", "voice": "fixture.a""#)
            return Data(fixture.utf8)
        }
        #endif
        return Data(json.utf8)
    }

    static func sample() throws -> StoryIndex {
        try StoryIndex(story: JSONDecoder().decode(Story.self, from: data))
    }
}
