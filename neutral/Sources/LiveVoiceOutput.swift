#if os(iOS)
import Foundation
@preconcurrency import AVFoundation

/// Single-use output. Every method, including completion, belongs to the mixer's
/// serial queue. Core Audio only hands a generation and a buffer number back.
/// The bounded 25 s backing store allows a route change to continue at the
/// last played sample, even before a complete AAC file is available.
final class LiveVoiceOutput: @unchecked Sendable {
    private static let hz = 24_000.0
    private static let block = 12_000
    private static let capacity = 600_000
    private let queue: DispatchQueue
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let pitch = AVAudioUnitTimePitch()
    private let format: AVAudioFormat
    private var finished: (@Sendable (Bool) -> Void)?
    private var deadline: DispatchWorkItem?
    private var watch: UInt64 = 0
    private var generation: UInt64 = 0
    // Keep the decoder's immutable packets until the corresponding audio has
    // played. The timeline stays absolute across pauses and route changes.
    private struct PlaybackPCM {
        private var packets = [[Float]]()
        private var head = 0
        private var base = 0
        private(set) var count = 0

        mutating func append(_ samples:[Float]) {
            // Bound metadata even for an adversarial stream of tiny fragments.
            if samples.count < 512, head < packets.count, packets[packets.count-1].count < 512 {
                packets[packets.count-1].append(contentsOf:samples)
            } else {
                packets.append(samples)
            }
            count += samples.count
        }

        mutating func discard(before played:Int) {
            // Scheduled buffers can be discarded by the system. Retire only
            // complete packets below the acknowledged playback position.
            while head < packets.count, base + packets[head].count <= played {
                base += packets[head].count
                packets[head] = []
                head += 1
            }
            if head == packets.count {
                packets.removeAll(keepingCapacity:true)
                head = 0
            }
        }

        func copy(_ range:Range<Int>, into channel:UnsafeMutablePointer<Float>) -> Bool {
            guard range.lowerBound >= base, range.upperBound <= count else { return false }
            var skip = range.lowerBound-base, written = 0
            for i in head..<packets.count {
                let packet = packets[i]
                if skip >= packet.count { skip -= packet.count; continue }
                let n = min(packet.count-skip,range.count-written)
                packet.withUnsafeBufferPointer { buffer in
                    if let start=buffer.baseAddress {
                        channel.advanced(by:written).update(from:start.advanced(by:skip),count:n)
                        written += n
                    }
                }
                if written == range.count { return true }
                skip = 0
            }
            return written == range.count
        }
    }
    private var pcm = PlaybackPCM()
    private var scheduled = 0
    private var played = 0
    private var origin = 0
    private var checkpoint = 0
    // Render callbacks have generation tickets. A timestamp from the retired
    // graph must not be added to the tail's new origin on a rapid second pause.
    private var retiredHostTime: UInt64?
    private var retiredPlayerTime:(frame:Int64,rate:Double)?
    private func retireRenderTime() {
        guard let time=node.lastRenderTime else { return }
        if time.isHostTimeValid { retiredHostTime=max(retiredHostTime ?? 0,time.hostTime) }
        if let stamp=node.playerTime(forNodeTime:time), stamp.sampleTime>0 {
            retiredPlayerTime=(stamp.sampleTime,stamp.sampleRate)
        }
    }
    private var needsRecovery = false
    private var sampleClock: DispatchSourceTimer?
    private var received = [Int:Int]()
    private var inFlight = 0
    private var configured = false
    // A trial owns a separate graph. Probe only its post-volume mixer and
    // never the microphone, music or effects. No dispatch back into the
    // generator, no PCM copies, and no blocking lock on the render callback.
    private final class Signal: @unchecked Sendable {
        private let lock=NSLock()
        private var hit=false
        private var audible=true
        func observeOutput(_ enabled:Bool) {
            lock.lock()
            defer { lock.unlock() }
            if enabled != audible {
                audible=enabled
                voicedFrames=0
                hit=false
            }
        }
        private var voicedFrames=0
        private var sampleRate:Double?
        // The audio queue owns the revision. A mixer callback already queued
        // by the old route can arrive after its tap has been removed.
        private(set) var revision:UInt64=0
        func resetGraph() {
            lock.lock()
            defer { lock.unlock() }
            revision &+= 1
            voicedFrames=0
            sampleRate=nil
            hit=false
        }
        var observed:Bool { lock.lock();defer { lock.unlock() };return hit }
        func inspect(_ buffer:AVAudioPCMBuffer, revision expected:UInt64) {
            guard lock.try() else { return }
            defer { lock.unlock() }
            guard expected==revision, audible, let channel=buffer.floatChannelData?[0], buffer.frameLength>0 else { return }
            let data=UnsafeBufferPointer(start:channel,count:Int(buffer.frameLength))
            let hz=buffer.format.sampleRate
            guard hz.isFinite, (8_000...384_000).contains(hz) else { return }
            // Reject a single click even at a large hardware tap size.
            // Frames at the old rate cannot satisfy the new route's threshold.
            if sampleRate != hz { sampleRate=hz;voicedFrames=0;hit=false }
            guard !hit else { return }
            let window=max(1,Int(hz/200))
            for offset in stride(from:0,to:data.count,by:window) {
                let count=min(window,data.count-offset)
                var energy:Float=0
                for i in offset..<(offset+count) { energy += data[i] * data[i] }
                if energy.isFinite, energy > 3.1623e-7 * Float(count) {
                    voicedFrames += count
                    if voicedFrames >= window*3 { hit=true;return }
                } else { voicedFrames=0 }
            }
        }
    }
    private var signal:Signal?
    private var tapInstalled=false
    func measureSignal() { if !configured { signal=Signal() } }
    // Only the mixer reads the system volume. A silent run cannot become
    // the first audible sample after a later volume increase.
    func observeOutput(_ enabled:Bool) { signal?.observeOutput(enabled) }
    var renderedSignal:Bool { signal?.observed == true }

    var onBuffering: (@Sendable (Bool) -> Void)?
    /// Installed only after the first accepted packet. Recheck on the mixer
    /// queue after any engine restart, route rebuild or underrun refill.
    var levelAtPlay: (@Sendable (Float) -> Float?)?
    private var buffering = false
    private var paused = false
    private(set) var sealed = false
    private(set) var underruns = 0
    var identity: ObjectIdentifier { ObjectIdentifier(engine) }
    var running: Bool { finished != nil && !paused && engine.isRunning && node.isPlaying }
    var volume: Float {
        get { node.volume }
        set { node.volume = newValue.isFinite ? min(1,max(0,newValue)) : 0 }
    }
    var hasAudio: Bool { running && inFlight > 0 }
    var duration: Double { Double(pcm.count) / Self.hz }
    var mediaTime: (Double,Double)? {
        guard sealed, running else { return nil }
        return (position,duration)
    }
    var position: Double { Double(cursor) / Self.hz }
    private var cursor: Int {
        // A device can stop before the configuration-change notification.
        // Retain the last measured position even after its node clock vanishes.
        guard finished != nil, !paused, let time=node.lastRenderTime,
              !time.isHostTimeValid || retiredHostTime.map({ time.hostTime > $0 }) != false,
              let stamp=node.playerTime(forNodeTime:time),
              stamp.sampleRate.isFinite, stamp.sampleRate > 0, stamp.sampleTime >= 0 else {
            return max(played,checkpoint)
        }
        // On a device without a usable host timestamp the node can briefly
        // retain its old relative clock even after stop(). A second pause in
        // that interval cannot spend the same frame count twice.
        if !time.isHostTimeValid, let retired=retiredPlayerTime,
           retired.frame == stamp.sampleTime, retired.rate == stamp.sampleRate {
            return max(played,checkpoint)
        }
        retiredPlayerTime=nil
        let frames = Double(stamp.sampleTime) * Self.hz / stamp.sampleRate
        checkpoint = max(played,checkpoint,origin + Int(min(Double(scheduled-origin),frames)))
        return checkpoint
    }
    init?(queue:DispatchQueue, rate:Double, volume:Float, semitones:Double,
          finished:@escaping @Sendable (Bool) -> Void) {
        guard let format=AVAudioFormat(standardFormatWithSampleRate:Self.hz,channels:1),
              rate.isFinite, (0.25...4).contains(rate), semitones.isFinite, abs(semitones)<=24 else { return nil }
        self.format=format
        self.queue=queue
        self.finished=finished
        engine.attach(node)
        engine.attach(pitch)
        pitch.pitch=Float(semitones*100)
        pitch.rate=Float(rate)
        self.volume=volume
    }
    func setRate(_ rate:Double) {
        guard rate.isFinite, (0.25...4).contains(rate), finished != nil else { return }
        pitch.rate=Float(rate)
    }

    /// No per-block normalization or fades. These are *adjacent*, nonoverlapping
    /// 24 kHz samples. Replacing or blending their edges would remove phonemes.
    func append(_ samples:[Float], startIf:() -> Bool = { true }) -> Bool {
        guard finished != nil, !sealed, !samples.isEmpty,
              samples.count <= Self.capacity - pcm.count,
              samples.allSatisfy({ $0.isFinite && abs($0) <= 1 }) else { return false }
        if inFlight == 0 && !paused && !needsRecovery { cancelDeadline() }
        pcm.append(samples)
        guard !paused, !needsRecovery else { return true }
        if (configured && !engine.isRunning) || (inFlight > 0 && !node.isPlaying) {
            holdForRecovery()
            return true
        }
        if inFlight == 0, played > 0 {
            // No committed buffer remains. Reset the player's time origin to
            // exclude the gap from the text-following media clock.
            underruns += 1
            reset(at:played)
        }
        return pump(startIf:startIf)
    }

    func seal() {
        guard !sealed, finished != nil else { return }
        sealed=true
        if !paused && !needsRecovery && inFlight == 0 { end(played == pcm.count && played > 0);return }
        // The last packet may have arrived while the device was parked,
        // before the ordinary seam timer. Only an actual restart can make
        // its buffered samples current, even when synthesis has finished.
        reportHeldOutput()
    }
    // A device stop or a deliberate pause is known immediately. Only
    // ordinary short gaps between generated blocks need the seam delay.
    private func reportHeldOutput() {
        guard !hasAudio, !buffering, let notify=onBuffering else { return }
        buffering=true
        notify(true)
    }
    func pause() {
        guard !paused, finished != nil else { return }
        stopSampling()
        checkpoint=cursor
        retireRenderTime()
        paused=true
        cancelDeadline()
        node.pause()
        engine.pause()
        reportHeldOutput()
    }
    func resume() -> Bool {
        guard finished != nil else { return false }
        if !paused && running { return true }
        // The system can discard queued buffers while suspended, even
        // when a render timestamp survives. Requeue only the retained tail
        // and invalidate previous callbacks before starting the device.
        reset(at:cursor)
        paused=false
        if played == pcm.count && sealed { end(played > 0);return true }
        if pump() { return true }
        reset(at:max(played,checkpoint))
        return pump()
    }
    /// On a graph configuration change pending buffers may have been returned
    /// unplayed. Invalidate old callbacks *before* stopping the graph.
    func recover() -> Bool {
        guard finished != nil else { return false }
        reset(at:cursor)
        if paused { return true }
        if sealed && played == pcm.count { end(played > 0);return true }
        return pump()
    }

    private func reset(at frame:Int) {
        cancelDeadline()
        stopSampling()
        needsRecovery=false
        retireRenderTime()
        generation &+= 1
        node.stop()
        engine.stop()
        // A discarded clock cannot lend its signal to a silent new graph.
        // A previously published first-sound timestamp stays with the trial.
        if tapInstalled {
            engine.mainMixerNode.removeTap(onBus:0)
            tapInstalled=false
        }
        signal?.resetGraph()
        inFlight=0
        received.removeAll(keepingCapacity:true)
        checkpoint=frame
        played=frame
        scheduled=frame
        origin=frame
    }
    private func pump(startIf:() -> Bool = { true }) -> Bool {
        guard finished != nil, !paused else { return false }
        if !engine.isRunning {
            let device=engine.outputNode.outputFormat(forBus:0)
            guard device.channelCount > 0, device.sampleRate > 0 else { return false }
            if !configured {
                engine.connect(node,to:pitch,format:format)
                engine.connect(pitch,to:engine.mainMixerNode,format:format)
                configured=true
            }
            if let signal, !tapInstalled {
                let revision=signal.revision
                engine.mainMixerNode.installTap(onBus:0,bufferSize:512,format:nil) { data,_ in
                    signal.inspect(data,revision:revision)
                }
                tapInstalled=true
            }
            engine.prepare()
            do { try engine.start() } catch { return false }
        }
        // A short phrase, its retained tail and the inter-phrase pause
        // can occupy three slots with less than half a second of audio.
        // Queue one more already available block only in that case. Keep
        // the original 36,000-frame bound and never delay the first play.
        pcm.discard(before:played)
        while scheduled < pcm.count,
              inFlight < 3 || (inFlight == 3 && scheduled - played < Self.block) {
            let begin=scheduled, end=min(begin+Self.block,pcm.count)
            let frames=AVAudioFrameCount(end-begin)
            guard let buffer=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:frames),
                  let channel=buffer.floatChannelData?[0] else { return false }
            buffer.frameLength=frames
            guard pcm.copy(begin..<end,into:channel) else { return false }
            scheduled=end
            inFlight += 1
            let stamp=generation
            node.scheduleBuffer(buffer,completionCallbackType:.dataPlayedBack) { [weak self] _ in
                self?.queue.async { [weak self] in self?.complete(stamp,begin,end) }
            }
        }
        if inFlight > 0, !node.isPlaying {
            if let levelAtPlay {
                guard let current=levelAtPlay(volume) else { return false }
                volume=current
            }
            guard startIf() else { return false }
            node.play()
        }
        if inFlight > 0 && running { sampleCursor() }
        else { stopSampling() }
        if deadline == nil { protect() }
        updateBuffering()
        return inFlight == 0 || running
    }

    // Ignore a short seam between generated chunks. The existing watchdog
    // revision invalidates the delayed update on refill, pause or teardown.
    private func updateBuffering() {
        guard let notify=onBuffering else { return }
        if inFlight > 0 {
            if buffering && running { buffering=false;notify(false) }
            return
        }
        guard !sealed, !buffering else { return }
        let stamp=watch
        queue.asyncAfter(deadline:.now() + .milliseconds(150)) { [weak self] in
            guard let self, self.watch==stamp, !self.sealed, !self.paused,
                  self.inFlight==0, self.finished != nil, !self.buffering else { return }
            self.buffering=true
            self.onBuffering?(true)
        }
    }

    private func complete(_ stamp:UInt64, _ begin:Int, _ end:Int) {
        guard generation == stamp, finished != nil, begin >= played,
              received[begin] == nil, inFlight > 0 else { return }
        // An interrupted graph can return queued, unrendered buffers before
        // the owning mixer processes the route change. Do not advance over
        // them or report successful EOF. The owner, not this callback, resumes.
        guard running else { holdForRecovery(); return }
        received[begin]=end
        while let next=received.removeValue(forKey:played) {
            played=next
            inFlight -= 1
        }
        cancelDeadline()
        if paused { return }
        if played == pcm.count, sealed { self.end(true);return }
        if !pump() { self.end(false) }
    }

    private func holdForRecovery() {
        reset(at:cursor)
        if !paused {
            needsRecovery = true
            reportHeldOutput()
            protect()
        }
    }

    // The node clock can disappear on a route change even when no UI
    // subscribes to position. Sample only while PCM is actually playing.
    private func sampleCursor() {
        guard sampleClock == nil else { return }
        let timer=DispatchSource.makeTimerSource(queue:queue)
        let owner=generation
        timer.schedule(deadline:.now() + .milliseconds(60),
                       repeating:.milliseconds(60),leeway:.milliseconds(10))
        timer.setEventHandler { [weak self] in
            guard let self, self.generation == owner, self.sampleClock != nil else { return }
            guard self.inFlight > 0 else { self.stopSampling();return }
            // A graph can stop without a completion and come back before
            // the route handler. Keep observing until recovery or timeout.
            guard self.running else { self.reportHeldOutput();return }
            if self.buffering { self.updateBuffering() }
            _ = self.cursor
        }
        sampleClock=timer
        timer.resume()
#if DEBUG && os(iOS) && targetEnvironment(simulator)
        HelpQuietProbe.shared.mark(9)
#endif
    }

    private func stopSampling() {
#if DEBUG && os(iOS) && targetEnvironment(simulator)
        if sampleClock != nil { HelpQuietProbe.shared.mark(10) }
#endif
        sampleClock?.cancel()
        sampleClock=nil
    }

    private func cancelDeadline() {
        watch &+= 1
        deadline?.cancel()
        deadline=nil
    }
    private func protect() {
        guard !paused, finished != nil else { return }
        let stamp=watch
        let check=DispatchWorkItem { [weak self] in
            guard let self, self.watch==stamp, !self.paused else { return }
            self.end(false)
        }
        deadline=check
        // Bounds a lost device callback or a wedged generator. A full buffer
        // at the slowest supported rate takes two seconds. Neither this guard
        // nor a playback gap reuses the automatic three-second startup budget.
        queue.asyncAfter(deadline:.now() + (inFlight > 0 ? 8 : 32),execute:check)
    }
    private func end(_ ok:Bool) {
        let callback=finished
        stop()
        callback?(ok)
    }
    func stop() {
        guard finished != nil else { return }
        finished=nil
        onBuffering=nil
        levelAtPlay=nil
        if tapInstalled { engine.mainMixerNode.removeTap(onBus:0);tapInstalled=false }
        reset(at:0)
        pcm = PlaybackPCM()
    }
}
#endif
