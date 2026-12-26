import Foundation
import Dispatch

// Model-independent input rows. All tensors are from the pinned public files.
struct HostTables {
    struct Dimensions { let cpHidden=1024, vocab=3072 }
    let cfg=Dimensions()
    let hidden=1024
    let projectsForCodePredictor=false
    let rows:Data
    init(_ file:URL) throws {
        rows=try Data(contentsOf:file,options:.alwaysMapped)
        guard rows.count==128+15*2048*1024*4 else { throw Probe.Failure.layout }
    }
    func cpRow(_ group:Int,_ code:Int) -> [Float] {
        precondition((0..<15).contains(group) && (0..<2048).contains(code))
        let p=128+((group*2048)+code)*4096
        return rows.withUnsafeBytes { (raw:UnsafeRawBufferPointer) in
            Array(UnsafeRawBufferPointer(rebasing:raw[p..<(p+4096)]).bindMemory(to:Float.self))
        }
    }
}

enum LocalMandarin { enum Issue:Error { case cancelled } }

@main enum Probe {
    enum Failure:Error { case layout,cancellation,invalid,repeated,output }
    static func main() throws {
        guard CommandLine.arguments.count==2 else { throw Failure.layout }
        let root=URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
        let core=root.appendingPathComponent("coreml")
        let host=try HostTables(root.appendingPathComponent("host/cp_codec_embedding.npy"))
        let raw=try FileHandle.standardInput.readToEnd() ?? Data()
        let rows=5
        guard raw.count==8192*rows else { throw Failure.layout }
        let states=raw.withUnsafeBytes { (x:UnsafeRawBufferPointer) in Array(x.bindMemory(to:Float.self)) }
        do {
            _=try ReferenceDialogueDecoder.CodePredictor(root:core,host:host,cancelled:{true})
            throw Failure.cancellation
        } catch LocalMandarin.Issue.cancelled {}
        let start=DispatchTime.now().uptimeNanoseconds
        let predictor=try ReferenceDialogueDecoder.CodePredictor(root:core,host:host,cancelled:{false})
        let setup=DispatchTime.now().uptimeNanoseconds-start
        let vector=Array(states.prefix(1024))
        var cancelled=0
        do {
            _=try predictor.predict(hidden:vector,token:vector,host:host,cancelled:{
                cancelled+=1
                return cancelled>=4
            })
            throw Failure.cancellation
        } catch LocalMandarin.Issue.cancelled {}
        guard cancelled>=4 else { throw Failure.cancellation }
        var bad=vector
        bad[13] = .nan
        if (try? predictor.predict(hidden:bad,token:vector,host:host,cancelled:{false})) != nil {
            throw Failure.invalid
        }
        if (try? predictor.predict(hidden:vector,token:[],host:host,cancelled:{false})) != nil {
            throw Failure.invalid
        }
        var elapsed=[UInt64]()
        var codes=[Int32]()
        for i in 0..<rows {
            let first=i*2048
            let hidden=Array(states[first..<(first+1024)])
            let token=Array(states[(first+1024)..<(first+2048)])
            let a=DispatchTime.now().uptimeNanoseconds
            let output=try predictor.predict(hidden:hidden,token:token,host:host,cancelled:{false})
            elapsed.append(DispatchTime.now().uptimeNanoseconds-a)
            guard output.count==15 && output.allSatisfy({(0..<2048).contains($0)}) else { throw Failure.output }
            codes.append(contentsOf:output.map(Int32.init))
        }
        guard codes.prefix(15).elementsEqual(codes.suffix(15)) else { throw Failure.repeated }
        // The parent consumes this small binary message in local memory.
        // No state, predicted code or waveform is included in the job log.
        try ([setup]+elapsed).withUnsafeBytes { try FileHandle.standardOutput.write(contentsOf:Data($0)) }
        try codes.withUnsafeBytes { try FileHandle.standardOutput.write(contentsOf:Data($0)) }
    }
}
