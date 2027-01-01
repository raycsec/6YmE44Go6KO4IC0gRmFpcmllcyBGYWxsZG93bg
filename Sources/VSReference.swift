#if canImport(Accelerate) && canImport(CoreML)
import Accelerate
import Foundation

/// Both backends share tokenizer, sampling, vocoder, cancellation and stop semantics.
@available(iOS 18.0, macOS 15.0, *)
protocol DialogueDecoder: AnyObject {
    var usePrefixCache: Bool { get set }
    var eosOnArgmax: Bool { get set }
    func generate(prompt: Prompt, sampler: inout Sampler, eos: Int, maxNew: Int?,
                  cancelled: () -> Bool, onFrame: (Int, ArraySlice<Int64>) throws -> Void) throws -> GenResult
}

@available(iOS 18.0, macOS 15.0, *)
extension ANETalkerEngine: DialogueDecoder {}

/// Full Accelerate decoder for development machines. Devices can instantiate
/// only its isolated code predictor if Core ML returns an invalid codeword.
/// Both use the original matrices of the already verified 0.6B export.
@available(iOS 18.0, macOS 15.0, *)
final class ReferenceDialogueDecoder {
    private typealias Vector = [Float]
    #if os(macOS) || targetEnvironment(simulator)
    private let host: HostTables
    private let pad: Vector
    var usePrefixCache = false
    var eosOnArgmax = true
    #endif

    /// Offline model fingerprint pins the order and size of every constant.
    /// No dynamic code, graph compilation, Python or runtime dependencies.
    private struct Matrices {
        let file: Data
        let spans: [(start:Int, count:Int)]
        init(_ root: URL, _ name: String, _ count: Int) throws {
            let url = root.appendingPathComponent(name + ".mlmodelc/weights/weight.bin")
            let bytes = try Data(contentsOf:url,options:.alwaysMapped)
            var items: [(Int,Int)] = []
            try bytes.withUnsafeBytes { raw in
                func word(_ i: Int) -> Int {
                    Int(UInt32(littleEndian:raw.loadUnaligned(fromByteOffset:i,as:UInt32.self)))
                }
                guard raw.count > 64, word(0) == count, word(4) == 2 else { throw Fault.layout }
                var offset = 64
                for _ in 0..<count {
                    guard offset >= 64 && offset <= raw.count-64, word(offset) == 0xdeadbeef,
                          word(offset+4) == 1, word(offset+12) == 0, word(offset+20) == 0 else {
                        throw Fault.layout
                    }
                    let length = word(offset+8)
                    let start = word(offset+16)
                    guard start == offset+64, length > 0 && length%2 == 0,
                          start <= raw.count-length else { throw Fault.layout }
                    items.append((start,length/2))
                    offset = (start+length+63) & ~63
                }
                guard offset == raw.count else { throw Fault.layout }
            }
            file = bytes
            spans = items
        }
        func vector(_ index: Int, _ count: Int) throws -> Vector {
            guard spans.indices.contains(index) && spans[index].count == count else { throw Fault.layout }
            var values = Vector(repeating:0,count:count)
            let start = spans[index].start
            file.withUnsafeBytes { (raw:UnsafeRawBufferPointer) in
                let half = raw.baseAddress!.advanced(by:start).assumingMemoryBound(to:UInt16.self)
                widenHalf(half,&values,count)
            }
            return values
        }
    }

    private enum Fault: Error { case layout, input, invalid }
    #if arch(arm64) && VOICE_NATIVE_ROWS
    // Read each group of four rows in a single bounded native call.
    private struct Matrix {
        let rows:Int
        let columns:Int
        let data:Data
        let start:Int

        init(_ file:Matrices,_ index:Int,_ n:Int,_ m:Int) throws {
            guard file.spans.indices.contains(index), (1...6144).contains(n),
                  (1...3072).contains(m), n % 4 == 0, m % 8 == 0,
                  file.spans[index].count == n*m else { throw Fault.layout }
            rows=n
            columns=m
            data=file.file
            start=file.spans[index].start
        }

        @inline(__always) func project(_ signal:Vector) -> Vector {
            precondition(signal.count == columns)
            return data.withUnsafeBytes { (raw:UnsafeRawBufferPointer) in
                let bytes=2*rows*columns
                precondition(start <= raw.count-bytes)
                let p=raw.bindMemory(to:UInt8.self).baseAddress!.advanced(by:start)
                return Vector(unsafeUninitializedCapacity:rows) { out,n in
                    let ok=qwen_half_rows(p,bytes,signal,columns,out.baseAddress,rows)
                    precondition(ok == 1)
                    n=rows
                }
            }
        }
    }
    #else
    private struct Matrix {
        let rows: Int32
        let columns: Int32
        let values: Vector

        init(_ file: Matrices, _ index: Int, _ n: Int, _ m: Int) throws {
            rows = Int32(n)
            columns = Int32(m)
            values = try file.vector(index,n*m)
        }

        @inline(__always) func project(_ x: Vector) -> Vector {
            var y = Vector(repeating:0,count:Int(rows))
            cblas_sgemv(CblasRowMajor,CblasNoTrans,rows,columns,1,values,columns,x,1,0,&y,1)
            return y
        }
    }

    #endif
    /// Full-precision RMSNorm with the learned scale of each row.
    @inline(__always) private static func normalized(_ x:Vector, _ scale:Vector) -> Vector {
        var sum: Float = 0
        vDSP_svesq(x,1,&sum,vDSP_Length(x.count))
        let inversescale = 1.0 / sqrtf(sum / Float(x.count) + 0.000001)
        var y = x
        for i in y.indices { y[i] *= inversescale * scale[i] }
        return y
    }

    private struct Rotary {
        let cosines: Vector
        let sines: Vector
        init(_ position:Int) {
            var a = Vector(repeating:0,count:64)
            var b = a
            for i in 0..<64 {
                let phase = Double(position)*pow(1e6,-Double(i)/64.0)
                a[i] = Float(cos(phase)); b[i] = Float(sin(phase))
            }
            cosines = a
            sines = b
        }
        func rotate(_ x:inout Vector, start:Int, scale:Vector) {
            var rms: Float = 0
            for j in 0..<128 { rms += x[start+j]*x[start+j] }
            let inverse = 1/sqrtf(rms/128 + 0.000001)
            for j in 0..<64 {
                let u = x[start+j] * scale[j] * inverse
                let v = x[start+j+64] * scale[j+64] * inverse
                x[start+j] = u*cosines[j] - v*sines[j]
                x[start+j+64] = v*cosines[j] + u*sines[j]
            }
        }
    }

    private final class Block {
        let before, queryScale, keyScale, after: Vector
        let combine, project, expand, reduce: Matrix
        var keys = Vector()
        var values = Vector()
        init(_ file:Matrices, _ positions:[Int]) throws {
            before = try file.vector(positions[0],1024)
            combine = try Matrix(file,positions[1],4096,1024)
            queryScale = try file.vector(positions[2],128)
            keyScale = try file.vector(positions[3],128)
            project = try Matrix(file,positions[4],1024,2048)
            after = try file.vector(positions[5],1024)
            expand = try Matrix(file,positions[6],6144,1024)
            reduce = try Matrix(file,positions[7],1024,3072)
        }
        func reset(_ capacity:Int) {
            let length = capacity*1024
            if keys.count < length {
                keys = Vector(repeating:0,count:length)
                values = Vector(repeating:0,count:length)
            }
        }

        /// 16 query heads share eight key/value heads in adjacent pairs.
        func apply(_ x: inout Vector, position p: Int, rotation: Rotary) {
            var qkv = combine.project(ReferenceDialogueDecoder.normalized(x,before))
            for j in 0..<16 { rotation.rotate(&qkv,start:j*128,scale:queryScale) }
            for j in 0..<8 { rotation.rotate(&qkv,start:2048+j*128,scale:keyScale) }
            for j in 0..<1024 {
                keys[p*1024+j] = qkv[2048+j]
                values[p*1024+j] = qkv[3072+j]
            }
            var attended = Vector(repeating:0,count:2048)
            if p == 0 {
                for j in 0..<16 {
                    for d in 0..<128 { attended[j*128+d] = qkv[3072+j/2*128+d] }
                }
            } else {
                var scores = Vector(repeating:0,count:p+1)
                for j in 0..<16 {
                    let shift = j/2*128
                    let index = j*128
                    keys.withUnsafeBufferPointer { k in
                        qkv.withUnsafeBufferPointer { q in
                            // This exported graph has already folded 1/sqrt(128) into
                            // queryScale. A second scale flattens attention and prevents EOS.
                            cblas_sgemv(CblasRowMajor,CblasNoTrans,Int32(p+1),128,1,
                                        k.baseAddress! + shift,1024,q.baseAddress! + index,1,0,&scores,1)
                        }
                    }
                    var maximum = scores[0]
                    for d in 1...p { maximum = max(maximum,scores[d]) }
                    var mass:Float = 0
                    for d in 0...p {
                        let a = expf(scores[d]-maximum)
                        scores[d] = a
                        mass += a
                    }
                    values.withUnsafeBufferPointer { v in
                        attended.withUnsafeMutableBufferPointer { result in
                            cblas_sgemv(CblasRowMajor,CblasTrans,Int32(p+1),128,1/mass,
                                        v.baseAddress! + shift,1024,scores,1,0,result.baseAddress! + index,1)
                        }
                    }
                }
            }
            let delta = project.project(attended)
            for j in 0..<1024 { x[j] += delta[j] }
            let up = expand.project(ReferenceDialogueDecoder.normalized(x,after))
            var act = Vector(repeating:0,count:3072)
            for j in act.indices { act[j] = up[j] * up[3072+j] / (1 + expf(-up[j])) }
            let down = reduce.project(act)
            for j in 0..<1024 { x[j] += down[j] }
        }
    }

    private static func run(_ input:Vector, at pos:Int, table:[Rotary], blocks:[Block], final:Vector) -> Vector {
        var current = input
        for block in blocks { block.apply(&current,position:pos,rotation:table[pos]) }
        return Self.normalized(current,final)
    }

    @inline(__always) private static func argmax(_ v:Vector) throws -> Int {
        var at=0
        for i in v.indices {
            if !v[i].isFinite { throw Fault.invalid }
            if v[i] > v[at] { at=i }
        }
        return at
    }

    /// The predictor consumes no dialogue metadata and has no state shared
    /// between frames. Each call rewrites positions 0...15, including all KV
    /// positions that can be read. Interrupting one call cannot taint the next.
    final class CodePredictor {
        private let blocks: [Block]
        private let norm: Vector
        private let heads: [Matrix]
        private let angles = (0..<16).map(Rotary.init)

        init(root:URL, host:HostTables, cancelled:() -> Bool) throws {
            guard host.hidden == 1024, host.cfg.cpHidden == 1024,
                  host.cfg.vocab == 3072, !host.projectsForCodePredictor else { throw Fault.layout }
            #if arch(arm64) && VOICE_NATIVE_ROWS
            VoiceMemory.probe?.paths(mapped:true)
            #endif
            try VoiceMemory.check(.predictor,stage:.recovery)
            let file = try Matrices(root,"cp_ane",106)
            var layers: [Block] = []
            for i in 0..<5 {
                guard !cancelled() else { throw LocalMandarin.Issue.cancelled }
                #if arch(arm64) && VOICE_NATIVE_ROWS
                try VoiceMemory.check(.predictor,stage:.recovery)
                #else
                try VoiceMemory.check(.loading,stage:.recovery)
                #endif
                let index = 13+(i-1)*8
                let positions = i == 0 ? [0,1,3,4,7,9,10,12] : Array(index..<(index+8))
                let layer = try Block(file,positions)
                layer.reset(16)
                layers.append(layer)
            }
            blocks = layers
            norm = try file.vector(45,1024)
            heads = try (0..<15).map { i in
                guard !cancelled() else { throw LocalMandarin.Issue.cancelled }
                try VoiceMemory.check(.running,stage:.recovery)
                return try Matrix(file, i == 0 ? 46 : 53 + 4*(i-1), 2048, 1024)
            }
        }

        func predict(hidden:[Float], token:[Float], host:HostTables, cancelled:() -> Bool) throws -> [Int] {
            guard hidden.count == 1024, token.count == 1024,
                  hidden.allSatisfy({ $0.isFinite }), token.allSatisfy({ $0.isFinite }) else { throw Fault.invalid }
            guard !cancelled() else { throw LocalMandarin.Issue.cancelled }
            _ = ReferenceDialogueDecoder.run(hidden,at:0,table:angles,blocks:blocks,final:norm)
            var next = token
            var codes: [Int] = []
            codes.reserveCapacity(15)
            for g in 0..<15 {
                guard !cancelled() else { throw LocalMandarin.Issue.cancelled }
                let h = ReferenceDialogueDecoder.run(next,at:g+1,table:angles,blocks:blocks,final:norm)
                let code = try ReferenceDialogueDecoder.argmax(heads[g].project(h))
                guard (0..<2048).contains(code) else { throw Fault.invalid }
                codes.append(code)
                if g < 14 { next = host.cpRow(g,code) }
            }
            return codes
        }
    }

    #if os(macOS) || targetEnvironment(simulator)
    private let backbone: [Block]
    private let norm: Vector
    private let output: Matrix
    private let predictor: CodePredictor

    init(coreMLDirectory dir: URL, host: HostTables, cancelled: () -> Bool = { false }) throws {
        guard !cancelled() else { throw LocalMandarin.Issue.cancelled }
        self.host = host
        pad = host.textProj([host.cfg.ttsPad])
        guard host.hidden == 1024 && host.cfg.cpHidden == 1024 && host.cfg.vocab == 3072 else {
            throw Fault.layout
        }
        var layers: [Block] = []
        let one = try Matrices(dir,"talker0",115)
        let two = try Matrices(dir,"talker1",118)
        for file in [one,two] {
            guard !cancelled() else { throw LocalMandarin.Issue.cancelled }
            layers.append(try Block(file,[0,1,3,4,5,7,8,10]))
            for i in 0..<13 {
                guard !cancelled() else { throw LocalMandarin.Issue.cancelled }
                let offset = 11 + i*8
                layers.append(try Block(file,Array(offset..<(offset+8))))
            }
        }
        backbone = layers
        norm = try two.vector(115,1024)
        output = try Matrix(two,116,3072,1024)
        guard !cancelled() else { throw LocalMandarin.Issue.cancelled }
        predictor = try CodePredictor(root:dir,host:host,cancelled:cancelled)
        VoiceCompute.mark("Accelerate 0.6B decoder ready")
    }

    func generate(prompt: Prompt, sampler: inout Sampler, eos: Int, maxNew: Int?,
                  cancelled: () -> Bool, onFrame: (Int, ArraySlice<Int64>) throws -> Void) throws -> GenResult {
        let started=Date()
        let n=prompt.T
        let requested=maxNew ?? effectiveMaxTokens(prompt.nTextTokens)
        let cap=min(requested,1024-n)
        guard n>0, n<=256, cap>0, cap<=320, n*1024==prompt.embeds.count else { throw Fault.input }
        let table=(0..<max(16,n+cap)).map(Rotary.init)
        for b in backbone { b.reset(n+cap) }
        var hidden = Vector()
        for p in 0..<n {
            if cancelled() { throw LocalMandarin.Issue.cancelled }
            let row = Array(prompt.embeds[(p*1024)..<(p*1024+1024)])
            hidden = Self.run(row,at:p,table:table,blocks:backbone,final:norm)
        }
        let ready = Date()
        var codes:[Int64] = []
        var recent:[Int] = []
        var stop: QwenStopReason = requested > cap ? .contextFull : .maxTokens
        for f in 0..<cap {
            if cancelled() { stop = .cancelled; break }
            let logits=output.project(hidden)
            let top=try Self.argmax(logits)
            let pick=logits.withUnsafeBufferPointer { sampler.sample($0.baseAddress!,history:recent) }
            if pick == eos || (eosOnArgmax && top == eos) { stop = .eos; break }
            guard (0..<2048).contains(pick) else { throw Fault.invalid }
            let token=host.codecRow(pick)
            let subs=try predictor.predict(hidden:hidden,token:token,host:host,cancelled:cancelled)
            var next=token
            try host.addPredictedCodes(subs,to:&next)
            let group=[Int64(pick)]+subs.map(Int64.init)
            for d in 0..<1024 { next[d] += pad[d] }
            recent.append(pick)
            codes += group
            try onFrame(f+1,group[...])
            if f == 0 || (f+1)%8 == 0 { VoiceCompute.mark("Accelerate frame " + String(f+1)) }
            hidden=Self.run(next,at:n+f,table:table,blocks:backbone,final:norm)
        }
        return GenResult(codes:codes,frames:recent.count,stop:stop,promptLen:n,
                         prefillWall:ready.timeIntervalSince(started),loopWall:Date().timeIntervalSince(ready))
    }
    #endif
}

#if os(macOS) || targetEnvironment(simulator)
@available(iOS 18.0, macOS 15.0, *)
extension ReferenceDialogueDecoder: DialogueDecoder {}
#endif
#endif
