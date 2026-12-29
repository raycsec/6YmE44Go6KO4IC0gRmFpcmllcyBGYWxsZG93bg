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
        bytes=try DeskSeed.make(bytes,active:DeskSeed.enabled)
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
enum DeskSeed {
    enum Fault:Error {case shape,matte,bytes,selection,source,header,counts,alpha,colors}
    static let w=1280,h=720
    // Each neutral row has x, y, width, height, core, inner edge and base counts.
    static let cells:[[Int]]=[[865,69,323,20,711,5112,637],[864,89,274,20,663,4756,61],[868,188,301,20,462,4449,1109],[868,208,108,20,249,1811,100],[868,228,316,20,572,4978,770],[869,248,317,20,727,5513,100],[869,269,90,20,209,1560,31],[873,385,273,20,606,4391,463],[869,495,291,20,550,4527,743],[869,515,269,20,491,4625,264],[870,536,74,20,188,1267,25],[59,597,250,20,534,3964,502],[58,617,235,20,388,4170,142],[58,637,174,20,510,2916,54],[415,596,250,20,534,3964,502],[414,616,252,20,516,4409,115],[415,637,107,20,277,1833,30],[728,604,250,20,534,3964,502],[728,624,273,20,755,4570,135]]
    static let enabled=ProcessInfo.processInfo.arguments.contains("-DeskMatte")
    static func path(_ original:Bool)->String {
        original ? "Art/UI/Pages/m-origin.png":"Art/UI/Pages/m-clean.png"
    }
    static func make(_ data:Data,active:Bool)throws ->Data {
        guard active else {return data}
        guard var root=try JSONSerialization.jsonObject(with:data) as? [String:Any],
              var theme=root["theme"] as? [String:Any],
              theme["mobileInterface"] as? String=="third",theme["controls"]==nil
        else {throw Fault.source}
        theme.removeValue(forKey:"mobileInterface")
        theme["sprites"]=["deskHelp":path(true),"plate_deskHelp":path(false)]
        let lines=cells.map{ r -> [String:Any] in
            ["box":Array(r.prefix(4)),"zh":"A","ja":"B","size":14,"ink":"white"]
        }
        theme["pictureText"]=["deskHelp":["background":"plate_deskHelp","width":w,"height":h,"lines":lines] as [String:Any]]
        root["theme"]=theme
        return try JSONSerialization.data(withJSONObject:root,options:.sortedKeys)
    }
    static func roles()throws ->[UInt8] {
        var roles=[UInt8](repeating:0,count:w*h),outside=[Int]()
        for (i,r) in cells.enumerated() {
            let (x,y,width,height)=(r[0],r[1],r[2],r[3])
            let area=width*height
            guard r[4]+r[5]+r[6]==area,area%257 != 0 else {throw Fault.shape}
            for t in 0..<area {
                let p=(y+t/width)*w+x+t%width
                guard roles[p]==0 else {throw Fault.shape}
                let a=(257*t+73*i)%area
                roles[p]=a<r[4] ? 1:(a<r[4]+r[5] ? 2:3)
            }
        }
        // Distinct halo samples, spread over the seven-pixel perimeter union.
        // No original masks or glyph positions are present.
        for r in cells {
            for row in (r[1]-7)..<(r[1]+r[3]+7) {for col in (r[0]-7)..<(r[0]+r[2]+7) {
                let p=row*w+col
                if roles[p]==0 {roles[p]=5;outside.append(p)}
            }}
        }
        guard outside.count>=12631 else {throw Fault.shape}
        for p in outside {roles[p]=0}
        for j in 0..<12631 {roles[outside[j*outside.count/12631]]=4}
        return roles
    }
    static func images()throws -> (source:[UInt8],plate:[UInt8],zones:[UInt8]) {
        let roles=try roles()
        var colors=[UInt8](repeating:0,count:w*h*4)
        for p in roles.indices {
            let x=p%w,y=p/w,o=p*4
            colors[o]=(x/71+y/53)%2==0 ? 61:122
            colors[o+1]=222
            colors[o+2]=61
            colors[o+3]=(x==0 || y==0 || x==w-1 || y==h-1) ? 0:209
        }
        var source=colors
        for p in roles.indices {
            let o=p*4
            if roles[p]==1 {
                for c in 0..<4 {source[o+c]=255}
            } else if roles[p]==2 || roles[p]==4 {
                source[o]=183;source[o+3]=p%2==0 ? 242:210
            }
        }
        return (source,colors,roles)
    }
    static func measure(_ source:[UInt8],_ clean:[UInt8],_ roles:[UInt8])throws ->[Int] {
        guard roles.count==w*h,source.count==4*w*h,clean.count==source.count,cells.count==19 else {throw Fault.shape}
        var counts=[Int](repeating:0,count:5)
        for p in roles.indices {
            let o=p*4,kind=Int(roles[p])
            guard (0..<5).contains(kind) else {throw Fault.counts}
            counts[kind]+=1
            if [1,2,4].contains(kind) {
                guard source[o+3]>209,clean[o+3]==209 else {throw Fault.alpha}
                let core=source[o]>235 && source[o+1]>235 && source[o+2]>235
                guard core==(kind==1) else {throw Fault.counts}
            } else {
                for c in 0..<4 where source[o+c] != clean[o+c] {throw Fault.colors}
            }
        }
        guard counts[1]==9476,counts[2]==72779,counts[4]==12631,counts[0]+counts[3]==826714 else {throw Fault.counts}
        for r in cells {
            var seen=[0,0,0,0]
            for y in r[1]..<(r[1]+r[3]) {for x in r[0]..<(r[0]+r[2]) {
                let p=y*w+x,c=Int(roles[p])
                guard (1...3).contains(c),clean[p*4+3]==209 else {throw Fault.alpha}
                seen[c]+=1
            }}
            guard seen==[0,r[4],r[5],r[6]] else {throw Fault.counts}
        }
        return counts
    }
    static func matte(_ actual:[UInt8],_ raw:[UInt8],bg:Int)throws {
        guard actual.count==4*w*h,raw.count==actual.count,bg==0 || bg==255 else {throw Fault.shape}
        for p in 0..<(w*h) {
            let o=p*4,a=Int(raw[o+3])
            guard actual[o+3]==255 else {throw Fault.matte}
            for channel in 0..<3 {
                let value=(Int(raw[o+channel])*a+bg*(255-a)+127)/255
                guard Int(actual[o+channel])==value else {throw Fault.matte}
            }
        }
    }
    static func difference(_ actual:[UInt8],_ roles:[UInt8])throws ->[[Int]] {
        var answers=[[Int]]()
        for r in cells {
            var probes=[[Int]](repeating:[],count:6)
            for y in r[1]..<(r[1]+r[3]) {for x in r[0]..<(r[0]+r[2]) {
                let p=y*w+x,k=roles[p]
                if k==1 || k==3 {for c in 0..<3 {probes[c+(k==1 ? 0:3)].append(Int(actual[4*p+c]))}}
            }}
            let m=probes.map{ row -> Int in
                let s=row.sorted()
                return s[s.count/2]+s[(s.count-1)/2]
            }
            let delta=(0..<3).map{m[$0]-m[$0+3]}
            // Values are doubled medians. G < 1, B < 3, red measured separately.
            guard abs(delta[1])<2,abs(delta[2])<6 else {throw Fault.colors}
            answers.append(delta)
        }
        return answers
    }
    static func png(_ rgba:[UInt8])->Data {
        var result=Data([137,80,78,71,13,10,26,10])
        func be(_ n:UInt32)->[UInt8] {[24,16,8,0].map{UInt8(truncatingIfNeeded:n >> $0)}}
        let lookup=(0...255).map { value -> UInt32 in
            var x=UInt32(value)
            for _ in 0..<8 {x=(x>>1)^((x&1)==0 ? 0:0xedb88320)}
            return x
        }
        func chunk(_ key:String,_ content:[UInt8]) {
            let data=Array(key.utf8)+content
            var crc = ~UInt32(0)
            for byte in data {
                crc=lookup[Int((crc ^ UInt32(byte))&255)] ^ (crc>>8)
            }
            result.append(contentsOf:be(UInt32(content.count)))
            result.append(contentsOf:data)
            result.append(contentsOf:be(~crc))
        }
        chunk("IHDR",be(UInt32(w))+be(UInt32(h))+[8,6,0,0,0])
        chunk("sRGB",[0]);chunk("gAMA",be(45455))
        var scan=[UInt8](),a:UInt32=1,b:UInt32=0
        for y in 0..<h {
            scan.append(0)
            scan.append(contentsOf:rgba[(y*w*4)..<((y+1)*w*4)])
        }
        for byte in scan {a=(a+UInt32(byte))%65521;b=(b+a)%65521}
        var deflate:[UInt8]=[120,1]
        for start in stride(from:0,to:scan.count,by:65535) {
            let end=min(scan.count,start+65535),n=end-start
            let lo=UInt8(n%256),hi=UInt8(n/256)
            deflate += [end==scan.count ? 1:0,lo,hi,~lo,~hi]
            deflate.append(contentsOf:scan[start..<end])
        }
        chunk("IDAT",deflate+be(b*65536+a));chunk("IEND",[])
        return result
    }
}
#endif
