import Foundation

/// Continuity-weighted pitch paths in overlapping 42 ms
/// windows. Only a broad envelope score is used for accepting an edit.
enum EnvelopeTrack {
    static let revision = "contour1"
    private struct Node {
        let period:Double?
        var cost:Double
        var previous:Int = -1
    }
    private static let n=252, hop=60
    private static let window=(0..<n).map { i in Float(0.5 - 0.5 * cos(2*Double.pi*Double(i)/Double(n))) }
    private static let overlap:[Double]=(0...85).map { lag in
        var a=0.0,b=0.0
        for i in lag..<n { a+=Double(window[i]*window[i-lag]) }
        for i in 0..<n { b+=Double(window[i]*window[i]) }
        return b/a
    }

    private struct Track {
        let contour:[Double]
        let median:Double
    }

    private static func estimate(_ pcm:[Float], cancelled: () -> Bool) -> Track? {
        guard !cancelled(), (12_000...600_000).contains(pcm.count) else { return nil }
        var x=[Float](repeating:0,count:pcm.count/4)
        var peak:Float=0
        for i in x.indices {
            let offset=i*4
            let value=0.25*(pcm[offset]+pcm[offset+1]+pcm[offset+2]+pcm[offset+3])
            guard value.isFinite, abs(value)<=2 else { return nil }
            x[i]=value
            peak=max(peak,abs(value))
        }
        guard peak>0.0001 else { return nil }
        var frame=[Float](repeating:0,count:n)
        var corr=[Double](repeating:0,count:86)
        var paths=[[Node]]()
        for offset in stride(from:0,through:x.count-n,by:hop) {
            if offset % 600 == 0 && cancelled() { return nil }
            var mean:Float=0
            for i in 0..<n { mean += x[offset+i] }
            mean /= Float(n)
            var power:Float=0, local:Float=0
            for i in 0..<n {
                let sample=x[offset+i]-mean
                local=max(local,abs(sample))
                frame[i]=sample*window[i]
                power += frame[i]*frame[i]
            }
            var layer=[Node(period:nil,cost:-0.45)]
            if local>peak*0.025 && power>0.000001 {
                for lag in 11...85 {
                    var r:Float=0
                    for i in lag..<n { r+=frame[i]*frame[i-lag] }
                    let v=Double(r/power)*overlap[lag]
                    corr[lag] = v>1 ? 1/v : v
                }
                for lag in 12...84 {
                    let a=corr[lag-1],b=corr[lag],c=corr[lag+1]
                    guard b>0.35, b>a, b>=c else { continue }
                    let fraction=0.5*(c-a)/max(2*b-a-c,1e-8)
                    let p=Double(lag)+max(-0.5,min(0.5,fraction))
                    layer.append(Node(period:p,cost:0.01*log2(p/12)-b))
                }
            }
            if let prev=paths.last {
                for i in layer.indices {
                    var best=Double.infinity
                    var index=0
                    for j in prev.indices {
                        let penalty:Double
                        if let a=prev[j].period,let b=layer[i].period { penalty=0.34*abs(log2(a/b)) }
                        else { penalty=(prev[j].period==nil)==(layer[i].period==nil) ? 0 : 0.14 }
                        let cost=prev[j].cost+penalty
                        if cost<best { best=cost;index=j }
                    }
                    layer[i].cost+=best
                    layer[i].previous=index
                }
            }
            paths.append(layer)
        }
        guard let last=paths.last,var k=last.indices.min(by:{ last[$0].cost<last[$1].cost }) else { return nil }
        var track=[(Int,Double)]()
        for i in paths.indices.reversed() {
            let node=paths[i][k]
            if let p=node.period { track.append((i,12*log2(6000/p))) }
            k=node.previous
        }
        guard track.count>=10, track.count*8>=paths.count else { return nil }
        track.reverse()
        let median=track.map(\.1).sorted()[track.count/2]
        var f=[Double]()
        var idx=0
        for i in paths.indices {
            while idx+1<track.count && track[idx+1].0<=i { idx+=1 }
            let a=track[idx],b=track[min(idx+1,track.count-1)]
            let u=Double(max(0,i-a.0))/Double(max(1,b.0-a.0))
            f.append(max(-8,min(8,a.1-median+u*(b.1-a.1))))
        }
        var points=[Double]()
        for j in 0..<20 {
            let center=Double(j)*Double(f.count-1)/19
            let middle=Int(center)
            var weight=0.0, total=0.0
            for i in (middle-63)...(middle+63) {
                let normalized=(Double(i)-center)/21
                let w=exp(-0.5*normalized*normalized)
                let q=i<0 ? -i-1 : i>=f.count ? 2*f.count-i-1 : i
                total+=w*f[max(0,min(q,f.count-1))]
                weight+=w
            }
            points.append(total/weight)
        }
        return Track(contour:points,median:median)
    }

    static func keeps(reference:[Float],original:[Float],adjusted:[Float],
                      cancelled: () -> Bool = { false }) -> Bool {
        guard let a=estimate(reference, cancelled:cancelled),
              let b=estimate(original, cancelled:cancelled),
              let c=estimate(adjusted, cancelled:cancelled), !cancelled() else { return false }
        func cost(_ x:Track)->Double {
            var error=0.0
            for i in a.contour.indices {
                let d=a.contour[i]-x.contour[i]
                error+=d*d
            }
            return (error/Double(a.contour.count)).squareRoot()
        }
        return cost(c)<=cost(b)+0.025 && abs(c.median-a.median)<=abs(b.median-a.median)+0.5
    }
}
