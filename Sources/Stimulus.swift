// Independent voiced formant sweeps. No recordings, user prompts or speech
// services are inputs. Integral phases ensure the two hosts get identical PCM.
import Foundation

struct Stimulus {
    let id:String
    let text:String
    let seed:UInt64
    let regions:[(Int,Int,Int)]

    static var all:[Self] {[
        Self(id:"question",text:"那把红伞，是不是你忘了拿？",seed:7129,
             regions:[(1280,180,213),(130,0,0),(1870,172,258)]),
        Self(id:"rush",text:"等等，先别上车！在对面站台！",seed:7130,
             regions:[(450,156,196),(60,0,0),(1020,181,138),(120,0,0),(1220,175,129)]),
        Self(id:"pause",text:"这就齐了吗？……啊，还有一个。",seed:7131,
             regions:[(1440,192,256),(680,0,0),(480,232,188),(130,0,0),(1330,213,151)]),
        Self(id:"linked",text:"沿着河边的小路往北走，就到了老钟楼前面。",seed:7132,
             regions:[(1800,136,151),(2270,151,117),(830,117,101)]),
        Self(id:"narrative",text:"一推开窗，风就鼓起了白色的窗帘，把院子里的桂花香也送了进来。",seed:7133,
             regions:[(1090,202,188),(190,0,0),(2400,213,167),(320,0,0),(3100,181,135)])
    ]}

    private func oscillate(_ phase:Int) -> Int {
        let tick=phase & 32767
        let p=tick*(32768-tick)
        let gain=Int(32767)*16*p/(5*32768*32768-4*p)
        return (phase & 32768)==0 ? gain : -gain
    }

    func pcm() -> [Int16] {
        var source=[Int16]()
        var phase=0
        let amplitudes=[[105,84,135,117,44,35,16],[115,143,53,132,44,37,22],[140,104,151,29,33,50,8]]
        let harmonics=[1,2,3,4,6,8,12]
        for (duration,from,to) in regions {
            let count=duration*24
            if from==0 {
                source.append(contentsOf:repeatElement(0,count:count))
                continue
            }
            for i in 0..<count {
                let pitch=from*1000+(to-from)*1000*i/count
                phase=(phase+pitch*65536/24_000_000)&65535
                let syllable=i/5100
                let tone=amplitudes[syllable%amplitudes.count]
                var value=0
                for k in harmonics.indices { value+=oscillate(phase*harmonics[k])*tone[k] }
                let edge=min(240,i,count-i)
                let shape=550+min(450,min(i%5100,5100-i%5100)/2)
                source.append(Int16(clamping:value*edge*shape/(240*1000*930)))
            }
        }
        return source
    }
}
