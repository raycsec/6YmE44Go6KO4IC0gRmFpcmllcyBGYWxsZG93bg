import Foundation
#if os(iOS) && !targetEnvironment(simulator)
import os
#endif

/// Conservative admission estimates for one source-space operation. These
/// are working bytes, not a measurement of the process footprint. ImageIO,
/// Photos and Metal can allocate their own private storage as well.
struct RenderBudget: Sendable {
    static let mib = 1 << 20
    let bytes: Int

    init(available: Int? = nil, physical: UInt64 = ProcessInfo.processInfo.physicalMemory) {
        let ceiling = min(384 * Self.mib, Int(clamping:physical / 8))
        if let available {
            // Leave room for a concurrent display, Photos and the OS.
            let usable = max(0, available) - 96 * Self.mib
            bytes = min(ceiling, max(0,usable) / 2)
        } else { bytes = ceiling }
    }

    static var current: Self {
        #if os(iOS) && !targetEnvironment(simulator)
        return Self(available:Int(clamping:os_proc_available_memory()))
        #else
        return Self()
        #endif
    }

    /// Alignment and a strict dimension bound precede every product. Export
    /// grids may be denser than a single valid source image.
    static func surface(_ size:CanvasSpec, pixel:Int = 4) -> Int? {
        guard (1...16_384).contains(size.width), (1...16_384).contains(size.height),
              size.width * size.height <= 67_108_864, pixel == 4 || pixel == 8 else { return nil }
        let pitch = ((size.width * pixel + 255) / 256) * 256
        return pitch * size.height
    }

    /// A software frame never borrows the Metal upload allowance. Reserve
    /// both the drawing surface and its result before creating the context,
    /// then charge each decoder plus cache insertions in this draw. Earlier
    /// cache entries already reduce the OS's available-memory measurement.
    struct Raster: Sendable {
        private let working:Int
        private(set) var retained=0
        init(_ budget:RenderBudget = .current) { working=budget.bytes }
        init?(output:CanvasSpec,budget:RenderBudget = .current) {
            guard output.valid,let surface=RenderBudget.surface(output),
                  surface<=budget.bytes/2 else { return nil }
            working=budget.bytes - 2*surface
        }
        func permits(_ input:CanvasSpec,oriented:Bool=false) -> Bool {
            guard input.valid,let decoded=RenderBudget.surface(input,pixel:8) else { return false }
            // One conservative 8-byte surface covers RGBA16, or the 4-byte
            // plane plus its bridge for native graphics. For an EXIF remap
            // include a provider copy and the independently reordered buffer.
            let copies=oriented ? 3:1
            return decoded <= (working-retained)/copies
        }
        mutating func retain(_ cost:Int) -> Bool {
            // Never let speculative caching eat the rest of this render's
            // working space. The compositor separately enforces its own cap.
            guard cost>0,cost<=working/4-retained else { return false }
            retained += cost
            return true
        }
    }

    /// A single unscaled PNG is validated and passed through byte-for-byte.
    /// A composite releases each layer before reading the next; charge only
    /// the most expensive layer, including decoding and any captured bytes.
    struct Export: Sendable {
        let budget: RenderBudget
        private(set) var layerPeak = 0
        private(set) var filmBytes = 0
        init(_ budget:RenderBudget = .current) { self.budget = budget }

        func permitsFile(_ length:Int) -> Bool {
            (1...512 * RenderBudget.mib).contains(length) && length <= budget.bytes / 2
        }

        mutating func include(_ size:CanvasSpec, length:Int, fresh:Bool) -> Bool {
            guard size.valid, permitsFile(length), let decoded = RenderBudget.surface(size,pixel:8) else {
                return false
            }
            // Mapped input can fault its entire range. A fresh read can also
            // require an immutable Foundation bridge and one 1 MiB read block.
            let source = length * (fresh ? 2:1) + (fresh ? RenderBudget.mib:0)
            layerPeak = max(layerPeak, source + decoded)
            return layerPeak + filmBytes <= budget.bytes
        }

        mutating func includeFilm(_ size:CanvasSpec, rowBytes:Int? = nil) -> Bool {
            guard size.valid, let still = RenderBudget.surface(size,pixel:8) else { return false }
            if let rowBytes {
                guard rowBytes > 0, rowBytes <= budget.bytes / size.height else { return false }
                filmBytes = max(still,rowBytes * size.height)
            } else { filmBytes = still }
            return filmBytes + layerPeak <= budget.bytes
        }

        /// AVFoundation needs to allocate the decoded frame before the
        /// compositor can inspect it. Validate both track dimensions and
        /// the transformed presentation size before requesting any frame.
        func permitsMovie(_ extent:CGSize) -> Bool {
            guard extent.width.isFinite, extent.height.isFinite,
                  (1...8192).contains(extent.width), (1...8192).contains(extent.height) else { return false }
            let size = CanvasSpec(width:Int(extent.width.rounded(.up)),height:Int(extent.height.rounded(.up)))
            var estimate = self
            return estimate.includeFilm(size) && estimate.permits(size)
        }

        func peak(for output:CanvasSpec, pixel:Int = 4) -> Int? {
            guard let bitmap = RenderBudget.surface(output,pixel:pixel) else { return nil }
            // Rendering and encoding are separate autorelease pools. The
            // encoder can retain the source bitmap plus two output buffers.
            let drawing = bitmap * 2 + layerPeak
            let encoding = bitmap * 3 + 4 * RenderBudget.mib
            return filmBytes + max(drawing,encoding)
        }

        func permits(_ output:CanvasSpec,pixel:Int = 4) -> Bool {
            guard let peak = peak(for:output,pixel:pixel) else { return false }
            return peak <= budget.bytes
        }
    }

    /// Count resident planes and both destinations before asking MetalFX to
    /// allocate surfaces. Linear/HDR modes also own two half-float bridges.
    struct Bake: Sendable {
        let bytes: Int
        let scaled: Bool
    }

    var planeLimit: Int { min(bytes,160 * Self.mib) }

    func permitsUpload(_ size:CanvasSpec, resident:Int) -> Bool {
        guard size.valid, resident >= 0, resident <= planeLimit, let texture=Self.surface(size) else { return false }
        // Up to eight decoded bytes per pixel, four premultiplication
        // staging bytes and four persistent texture bytes.
        return texture <= planeLimit-resident && texture * 4 <= bytes-resident
    }

    func bake(planes:Int, count:Int, canvas:CanvasSpec, output:CanvasSpec?, wide:Bool) -> Bake? {
        guard (1...160 * Self.mib).contains(planes), planes <= planeLimit, count>0,
              canvas.valid, let input=Self.surface(canvas) else { return nil }
        let limit=min(bytes, 256 * Self.mib)
        if let output, output.valid, let destination=Self.surface(output) {
            let surfaces = (input + destination) * (wide ? 3:1)
            if (!wide || surfaces <= 132 * Self.mib), planes + surfaces <= limit {
                return Bake(bytes:planes + surfaces,scaled:true)
            }
        }
        guard count>1, planes+input <= limit else { return nil }
        return Bake(bytes:planes + input,scaled:false)
    }
}

/// Admission spans encoding and the asynchronous, add-only Photos write.
/// Multiple game windows share this one working set. A second tap is never
/// queued into a scene whose contents might have changed by the time it runs.
@MainActor
enum PhotoAdmission {
    private static var active = false
    static func begin() -> Bool {
        guard !active else { return false }
        active = true
        return true
    }
    static func finish() { active = false }
}

/// One small identity per mounted picture. A delayed disappearance retires
/// only this view's receipts, never a newer page in this or another window.
@MainActor
final class PhotoSurface {
    private(set) var revision:UInt64 = 0
    var onRetire:(@MainActor () -> Void)?
    func retire() {
        revision &+= 1
        let refresh=onRetire
        onRetire=nil
        refresh?()
    }
}

/// Owned by the compositor actor. Admission happens before decoding or
/// creating any texture. Once committed, a command owns its lane until its
/// completion handler runs, even when the awaiting task is cancelled.
struct RenderFlight {
    struct Metrics: Sendable {
        fileprivate(set) var peakCount = 0
        fileprivate(set) var peakBytes = 0
        fileprivate(set) var inFlight = 0
        fileprivate(set) var bytes = 0
        fileprivate(set) var waiting = 0
        fileprivate(set) var cancelledBeforeSubmit = 0
        fileprivate(set) var discardedAfterSubmit = 0
    }
    private(set) var metrics = Metrics()
    private var active: UInt64?
    private var waiting: [(UInt64,CheckedContinuation<Bool,Never>)] = []
    var busy:Bool { active != nil }
    var nextWaiting:UInt64? { waiting.first?.0 }

    mutating func enter(_ id:UInt64, _ wait:CheckedContinuation<Bool,Never>) {
        if active == nil {
            active=id
            wait.resume(returning:true)
        } else {
            waiting.append((id,wait))
            metrics.waiting=waiting.count
        }
    }

    mutating func cancelWaiting(_ id:UInt64) {
        guard let index=waiting.firstIndex(where:{ $0.0==id }) else { return }
        let item=waiting.remove(at:index)
        metrics.waiting=waiting.count
        metrics.cancelledBeforeSubmit &+= 1
        item.1.resume(returning:false)
    }

    mutating func cancelQueued() {
        for item in waiting { item.1.resume(returning:false) }
        metrics.cancelledBeforeSubmit &+= waiting.count
        waiting.removeAll(keepingCapacity:false)
        metrics.waiting=0
    }

    mutating func submit(_ id:UInt64, bytes:Int) {
        precondition(id==active && metrics.inFlight==0 && bytes>0)
        metrics.bytes=bytes
        metrics.inFlight=1
        metrics.peakBytes=max(metrics.peakBytes,bytes)
        metrics.peakCount=max(metrics.peakCount,metrics.inFlight)
    }

    mutating func leave(_ id:UInt64, cancelled:Bool) {
        precondition(id==active)
        if cancelled {
            if metrics.inFlight==0 { metrics.cancelledBeforeSubmit &+= 1 }
            else { metrics.discardedAfterSubmit &+= 1 }
        }
        metrics.inFlight=0
        metrics.bytes=0
        if waiting.isEmpty { active=nil }
        else {
            let next=waiting.removeFirst()
            active=next.0
            metrics.waiting=waiting.count
            next.1.resume(returning:true)
        }
    }
}
