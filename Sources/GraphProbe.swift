// Isolated macOS CLI. Only generated formant sweeps and fixed neutral
// sentences are inputs. No public release, app or persistent model install.
import Foundation
import CryptoKit
#if canImport(CoreML)
import CoreML
#endif

// The standalone CLI does not link game storage, settings, a mixer or UI.
enum SpeechWorkshop {
    enum Availability {
        case off, unsupported, absent, detected, checking, ready, constrained, invalid, storage, pressure, loadFailure
    }
}

enum CheckFailure:Error { case input, digest, capture, graph, output }

// Measure real predictions on both the render worker and vocoder queue.
// No ML input or output arrays other than one temporary mono track are stored.
final class GraphProbe {
    static let live=GraphProbe()
    private let lock=NSLock()
    private var storage:[String:[Double]]=[:]
    var samples:[String:[Double]] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
    // Only touched on the caller thread, after the vocoder queue drains.
    var dry:[Float]=[]
    var attemptedRates:[Int]=[]
    var phase=0
    var failures=0
    // Sole render thread. Keep only aggregate diversity and bounds for the
    // 15 sub-codebooks. Individual codes are never recorded in the CI log.
    private var groups=[Set<Int>](repeating:[],count:15)
    private var frames=0
    func accept(_ values:[Int]) throws {
        guard values.count==groups.count, values.allSatisfy((0..<2048).contains) else { throw CheckFailure.output }
        for (i,value) in values.enumerated() { groups[i].insert(value) }
        frames+=1
    }
    func checked() throws -> [String:Int] {
        let counts=groups.map { $0.count }
        guard frames>10, let minimum=counts.min(),minimum>1 else { throw CheckFailure.output }
        return ["frames":frames,"checks":frames*15,"minimumDistinct":minimum,"maximumDistinct":counts.max() ?? 0]
    }

    func diag(_ name:String,_ values:[Int]) {
        let line=name+" "+values.map(String.init).joined(separator:" ")+"\n"
        try? FileHandle.standardOutput.write(contentsOf:Data(line.utf8))
    }
    func timed<T>(_ name:String,_ run:() throws -> T) throws -> T {
        let t=DispatchTime.now().uptimeNanoseconds
        let output=try run()
        let elapsed=Double(DispatchTime.now().uptimeNanoseconds-t)/1e6
        lock.lock()
        storage[name,default:[]].append(elapsed)
        lock.unlock()
        return output
    }

    struct Graph:Encodable {
        let stage:String
        let calls:Int
        let firstMs,medianMs,p95Ms,totalMs:Double
    }

    func summary(since offsets:[String:Int] = [:]) -> [Graph] {
        let samples=self.samples
        return samples.keys.sorted().compactMap { key in
            guard let values=samples[key] else { return nil }
            let raw=values.dropFirst(offsets[key,default:0])
            guard let first=raw.first else { return nil }
            let sorted=raw.sorted()
            return Graph(stage:key,calls:raw.count,firstMs:first,medianMs:sorted[sorted.count/2],
                         p95Ms:sorted[min(sorted.count-1,sorted.count*95/100)],totalMs:raw.reduce(0,+))
        }
    }
    func reset() {
        lock.lock()
        storage.removeAll()
        lock.unlock()
        dry=[]
    }
    struct Pass:Encodable {
        let condition:String
        let wall_s:Double
        let stages:[Graph]
    }
}

@main
enum PublicCoreML {
    static func log(_ event:String,_ data:some Encodable) throws {
        let encoded=try JSONEncoder().encode(data)
        var output=Data((event+" ").utf8)
        output.append(encoded)
        output.append(10)
        try FileHandle.standardOutput.write(contentsOf:output)
    }

    #if canImport(AVFoundation)
    @available(macOS 15,*)
    static func checkCodec(at workspace:URL) throws {
        let source=Stimulus.all[0].pcm().prefix(31_227).map { Float($0)/32768 }
        for rate in [22_050,24_000,32_000,44_100,48_000] {
            do { try autoreleasepool {
                let proposed=VoiceCacheAAC.encoderRates(sampleRate:rate)
                GraphProbe.live.diag("CODEC_RATES",[rate]+proposed)
                let file=workspace.appendingPathComponent("probe-\(rate).m4a")
                defer { try? FileManager.default.removeItem(at:file) }
                GraphProbe.live.attemptedRates=[]
                let data=try VoiceCacheAAC.encode(source,sampleRate:rate,cancelled:{false})
                try data.write(to:file,options:.withoutOverwriting)
                let check=try VoiceCacheAAC.validate(file,frames:source.count,sampleRate:rate,cancelled:{false})
                let restored=try LocalMandarin.mono24k(file)
                guard abs(Double(restored.count)-Double(source.count)*24_000/Double(rate)) <= 1024
                else { throw CheckFailure.output }
                let attempted=GraphProbe.live.attemptedRates
                guard let selected=attempted.last,let highest=proposed.first,
                      proposed.starts(with:attempted),highest <= rate*6,check.audible.lowerBound<3072,
                      abs(check.audible.upperBound-source.count)<=3072 else { throw CheckFailure.output }
                try log("CODEC",["sampleRate":rate,"selected":selected,"highest":highest,
                                  "attempts":attempted.count,"bytes":data.count,"frames":check.frames,
                                  "first":check.audible.lowerBound,"last":check.audible.upperBound,
                                  "decodedFrames":restored.count])
            } } catch {
                GraphProbe.live.failures+=1
                GraphProbe.live.diag("CODEC_FAILED",[rate,GraphProbe.live.phase,(error as NSError).code])
            }
        }
    }
    #endif

    static func raw(_ pcm:[Float],to destination:URL) throws {
        guard !pcm.isEmpty, pcm.allSatisfy({$0.isFinite}) else { throw CheckFailure.output }
        try pcm.withUnsafeBytes { try Data($0).write(to:destination,options:.withoutOverwriting) }
    }

    static func sha(_ value:Data) -> String {
        SHA256.hash(data:value).map { String(format:"%02x",$0) }.joined()
    }

    #if canImport(CoreML)
    /// A separate process per graph distinguishes platform-specific model
    /// initialization or prediction failures from the combined memory peak.
    /// Synthetic zero arrays test scheduling and output shapes only.
    @available(macOS 15,*)
    static func single(_ index:Int,at root:URL) throws {
        let plan:[(String,String?)]=[
            ("QwenSpeakerEncoder",nil),("upF","w12"),("upF","w20"),("upMall","w12"),
            ("talker0","prefill"),("talker0","decode"),("talker1","prefill"),
            ("talker1","decode"),("cp_ane",nil),("upMall","w20")
        ]
        guard plan.indices.contains(index) else { throw CheckFailure.input }
        let spec=plan[index]
        let config=MLModelConfiguration()
        config.computeUnits = .cpuOnly
        if let fn=spec.1 { config.functionName=fn }
        GraphProbe.live.diag("ISOLATE",[index,1])
        let start=ProcessInfo.processInfo.systemUptime
        let graph=try MLModel(contentsOf:root.appendingPathComponent("coreml/"+spec.0+".mlmodelc"),
                              configuration:config)
        GraphProbe.live.diag("ISOLATE",[index,2])
        var input=[String:Any]()
        for (name,feature) in graph.modelDescription.inputDescriptionsByName {
            guard let c=feature.multiArrayConstraint else { throw CheckFailure.input }
            let array=try MLMultiArray(shape:c.shape,dataType:c.dataType)
            array.withUnsafeMutableBytes { raw,_ in
                if let base=raw.baseAddress { memset(base,0,raw.count) }
            }
            if name=="n_frames" { array[0]=24 }
            input[name]=array
        }
        let feed=try MLDictionaryFeatureProvider(dictionary:input)
        let result:MLFeatureProvider
        if spec.0.hasPrefix("talker") {
            let state=graph.makeState()
            GraphProbe.live.diag("ISOLATE",[index,3])
            result=try graph.prediction(from:feed,using:state)
        } else {
            result=try graph.prediction(from:feed)
        }
        var count=0
        for feature in result.featureNames {
            guard let arr=result.featureValue(for:feature)?.multiArrayValue,arr.count>0,
                  arr[0].doubleValue.isFinite,arr[arr.count-1].doubleValue.isFinite else { throw CheckFailure.output }
            count += arr.count
        }
        guard count>0 else { throw CheckFailure.output }
        GraphProbe.live.diag("ISOLATE",[index,4,count,Int((ProcessInfo.processInfo.systemUptime-start)*1000)])
    }
    #endif

    static func main() throws {
        guard #available(macOS 15,*), (3...4).contains(CommandLine.arguments.count) else { throw CheckFailure.input }
        let workspace=URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
        let pins=URL(fileURLWithPath:CommandLine.arguments[2])
        let expected=try JSONDecoder().decode([String:String].self,from:Data(contentsOf:pins))
        let modelPath=workspace.appendingPathComponent("model",isDirectory:true)
        #if canImport(CoreML)
        if CommandLine.arguments.count==4,let index=Int(CommandLine.arguments[3]) {
            try single(index,at:modelPath)
            return
        }
        #endif
        #if REFERENCE_APPLE_TALKER && !CPU_VECTOR_BASELINE
        let result=workspace.appendingPathComponent("reference-results",isDirectory:true)
        #else
        let result=workspace.appendingPathComponent("results",isDirectory:true)
        #endif
        #if canImport(AVFoundation)
        try checkCodec(at:workspace)
        #endif
        try FileManager.default.createDirectory(at:result,withIntermediateDirectories:false)
        let clock=ProcessInfo.processInfo
        let verificationStart=clock.systemUptime
        guard try DialogueModelInstaller.verified(modelPath,cancelled:{false}) else { throw CheckFailure.digest }
        let verify=clock.systemUptime-verificationStart
        GraphProbe.live.diag("VERIFIED",[158])
        let start=clock.systemUptime
        let engine=try LocalMandarin(root:modelPath)
        let setup=clock.systemUptime-start
        try log("LOAD",["seconds":setup,"verify_s":verify])
        try log("WARMUP",GraphProbe.live.summary())
        GraphProbe.live.reset()
        var successes=0
        for cue in Stimulus.all {
            try autoreleasepool {
                let signal=cue.pcm()
                let checksum=signal.withUnsafeBytes { sha(Data($0)) }
                guard checksum==expected[cue.id] else { throw CheckFailure.digest }
                let source=signal.map { Float($0)/32768 }
                let offsets=GraphProbe.live.samples.mapValues { $0.count }
                let t0=clock.systemUptime
                var info:[String:Any]=["condition":cue.id,"text":cue.text,"accepted":false]
                let stem=result.appendingPathComponent(cue.id)
                func target(_ suffix:String) -> URL {
                    result.appendingPathComponent(cue.id+"-"+suffix+".raw")
                }
                GraphProbe.live.dry=[]
                do {
                    let take=try engine.render(reference:source,text:cue.text,seed:cue.seed,cancelled:{false})
                    guard !GraphProbe.live.dry.isEmpty else { throw CheckFailure.capture }
                    try raw(source,to:target("source"))
                    try raw(GraphProbe.live.dry,to:target("before"))
                    try raw(take.pcm,to:target("after"))
                    var timing=["inference_ms":take.milliseconds,"duration_s":take.seconds]
                    do {
                        let m4a=stem.appendingPathExtension("m4a")
                        let encodeBegin=clock.systemUptime
                        let encoded=try VoiceCacheAAC.encode(take.pcm,cancelled:{false})
                        timing["encode_ms"]=(clock.systemUptime-encodeBegin)*1000
                        try encoded.write(to:m4a,options:.withoutOverwriting)
                        let decodeBegin=clock.systemUptime
                        let decoded=try LocalMandarin.mono24k(m4a)
                        timing["decode_ms"]=(clock.systemUptime-decodeBegin)*1000
                        guard let onset=VoiceTrial.firstSignal(decoded) else { throw CheckFailure.output }
                        try raw(decoded,to:target("aac"))
                        timing["decoded_onset_ms"]=onset*1000
                        timing["bytes"]=Double(encoded.count)
                    } catch {
                        GraphProbe.live.failures+=1
                        GraphProbe.live.diag("AAC_FAILED",[24_000,GraphProbe.live.phase,(error as NSError).code])
                    }
                    let wall=clock.systemUptime-t0
                    timing["wall_s"]=wall
                    timing["rtf"]=wall/take.seconds
                    try log("RENDER_"+cue.id,timing)
                    info["accepted"]=true
                    successes+=1
                } catch LocalMandarin.Issue.rejected {
                    try FileHandle.standardOutput.write(contentsOf:Data(("QUALITY_GATE_REJECTED "+cue.id+"\n").utf8))
                }
                try log("STEPS",GraphProbe.Pass(condition:cue.id,wall_s:clock.systemUptime-t0,
                                                stages:GraphProbe.live.summary(since:offsets)))
                try JSONSerialization.data(withJSONObject:info).write(to:stem.appendingPathExtension("json"))
            }
        }
        #if REFERENCE_APPLE_TALKER
        let expectedGraphs:Set<String> = ["speaker","upF.w12","upF.w20","upMall.window12","upMall.window20",
                                         "host.prefill","host.decode","cp_accelerate"]
        try log("CODEBOOK",GraphProbe.live.checked())
        #else
        let base:Set<String> = ["speaker","talker0.prefill","talker1.prefill","talker0.decode",
            "talker1.decode","cp_ane","upF.w12","upF.w20","upMall.window12","upMall.window20"]
        let expectedGraphs=GraphProbe.live.samples["cp_accelerate"] == nil ? base : base.union(["cp_accelerate"])
        #if canImport(CoreML)
        try log("CODEBOOK",GraphProbe.live.checked())
        #endif
        #endif
        try log("PREDICTIONS",GraphProbe.live.summary())
        try log("RESULT",["accepted":successes,"attempted":Stimulus.all.count])
        if GraphProbe.live.failures>0 {
            try Data("failed".utf8).write(to:workspace.appendingPathComponent("audio-failure"))
        }
        guard Set(GraphProbe.live.samples.keys)==expectedGraphs, successes>0 else { throw CheckFailure.graph }
    }
}
