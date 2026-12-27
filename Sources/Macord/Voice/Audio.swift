import AVFoundation
import AudioToolbox
import CoreAudio
import os

/// Opus, by way of macOS's own codec.
final class OpusCodec {
    private var converter: AudioConverterRef?
    private let channels: UInt32
    private var packet: UnsafeMutableRawPointer?, left: UInt32 = 0
    private let description = UnsafeMutablePointer<AudioStreamPacketDescription>.allocate(capacity: 1)
    private let output = UnsafeMutableRawPointer.allocate(byteCount: 4000, alignment: 8)

    static func pcm(_ channels: UInt32) -> AudioStreamBasicDescription {
        .init(mSampleRate: 48000, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagsNativeFloatPacked, mBytesPerPacket: 4 * channels, mFramesPerPacket: 1, mBytesPerFrame: 4 * channels, mChannelsPerFrame: channels, mBitsPerChannel: 32, mReserved: 0)
    }

    /// Encodes when given a bitrate, decodes otherwise.
    init?(channels: UInt32, bitrate: UInt32? = nil) {
        self.channels = channels
        var raw = OpusCodec.pcm(channels)
        var opus = AudioStreamBasicDescription(mSampleRate: 48000, mFormatID: kAudioFormatOpus, mFormatFlags: 0, mBytesPerPacket: 0, mFramesPerPacket: 960, mBytesPerFrame: 0, mChannelsPerFrame: channels, mBitsPerChannel: 0, mReserved: 0)
        guard (bitrate == nil ? AudioConverterNew(&opus, &raw, &converter) : AudioConverterNew(&raw, &opus, &converter)) == noErr else { return nil }
        if var b = bitrate { AudioConverterSetProperty(converter!, kAudioConverterEncodeBitRate, 4, &b) }
    }
    deinit { if let converter { AudioConverterDispose(converter) }; description.deallocate(); output.deallocate() }

    /// 960 frames of sound to one packet. The first call or so gives nothing yet.
    func encode(_ samples: UnsafeMutablePointer<Float>) -> Data? {
        packet = UnsafeMutableRawPointer(samples)
        left = 960
        var list = AudioBufferList(mNumberBuffers: 1, mBuffers: .init(mNumberChannels: channels, mDataByteSize: 4000, mData: output))
        var n: UInt32 = 1, d = AudioStreamPacketDescription()
        _ = AudioConverterFillComplexBuffer(converter!, { _, n, list, _, me in
            let c = Unmanaged<OpusCodec>.fromOpaque(me!).takeUnretainedValue()
            guard c.left > 0 else { n.pointee = 0; return 1 }
            n.pointee = min(n.pointee, c.left)
            let stride = 4 * c.channels
            list.pointee.mBuffers.mNumberChannels = c.channels
            list.pointee.mBuffers.mData = c.packet! + Int((960 - c.left) * stride)
            list.pointee.mBuffers.mDataByteSize = n.pointee * stride
            c.left -= n.pointee
            return noErr
        }, Unmanaged.passUnretained(self).toOpaque(), &n, &list, &d)
        return n == 1 && d.mDataByteSize > 0 ? Data(bytes: output, count: Int(d.mDataByteSize)) : nil
    }

    /// One packet to at most `room` frames. Returns how many there were.
    func decode(_ data: Data, into samples: UnsafeMutablePointer<Float>, room: Int) -> Int {
        guard data.count <= 4000, !data.isEmpty else { return 0 }
        data.copyBytes(to: output.assumingMemoryBound(to: UInt8.self), count: data.count)
        packet = output
        left = UInt32(data.count)
        var list = AudioBufferList(mNumberBuffers: 1, mBuffers: .init(mNumberChannels: channels, mDataByteSize: UInt32(room) * 4 * channels, mData: samples))
        var n = UInt32(room)
        _ = AudioConverterFillComplexBuffer(converter!, { _, n, list, d, me in
            let c = Unmanaged<OpusCodec>.fromOpaque(me!).takeUnretainedValue()
            guard c.left > 0 else { n.pointee = 0; return 1 }
            n.pointee = 1
            list.pointee.mBuffers.mData = c.packet
            list.pointee.mBuffers.mDataByteSize = c.left
            c.description.pointee = .init(mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: c.left)
            d?.pointee = c.description
            c.left = 0
            return noErr
        }, Unmanaged.passUnretained(self).toOpaque(), &n, &list, nil)
        return Int(n)
    }
}

/// The microphone and speakers, for as long as a call lasts.
final class Audio {
    /// One person's sound on its way to the speakers.
    private final class Speaker {
        static let size = 1 << 14
        let ring = UnsafeMutablePointer<Float>.allocate(capacity: size * 2)
        var read = 0, write = 0, playing = false, volume: Float = 1
        let codec = OpusCodec(channels: 2)
        var expected: UInt16?, held: [UInt16: Data] = [:]
        var heard = Date.distantPast
        init() { ring.initialize(repeating: 0, count: Speaker.size * 2) }
        deinit { ring.deallocate() }
    }

    /// 20 ms of encoded microphone, or nil for silence. Called on `queue`.
    var onPacket: ((Data?) -> Void)?
    var isMuted = false { didSet { if isMuted != oldValue { queue.async { self.hang = 0 } } } }
    var isDeafened = false
    var sensitivity: Float = -50
    /// Loudness of the microphone in decibels.
    private(set) var level: Float = -90
    private(set) var hasInput = false

    let queue = DispatchQueue(label: "audio", qos: .userInteractive)
    private var unit: AudioUnit?
    private let lock = OSAllocatedUnfairLock()
    private var speakers: [UInt64: Speaker] = [:]
    private var volumes: [UInt64: Float] = [:]
    private let scratch = UnsafeMutablePointer<Float>.allocate(capacity: 2880 * 2)
    private let captured = UnsafeMutablePointer<Float>.allocate(capacity: 8192)
    private var pending: [Float] = []
    private var encoder: OpusCodec?
    private var hang = 0
    private var test: DispatchSourceTimer?

    deinit { stop(); scratch.deallocate(); captured.deallocate() }

    // MARK: Starting

    @discardableResult
    func start(input: Bool, inputDevice: AudioDeviceID?, outputDevice: AudioDeviceID?, processing: Bool, bitrate: Int) -> Bool {
        stop()
        encoder = OpusCodec(channels: 1, bitrate: UInt32(max(16000, min(bitrate, 128_000))))
        hasInput = input
        if open(input: input, inputDevice, outputDevice, processing) { return true }
        // Some devices refuse voice processing or a device of choice. Plain output still beats nothing.
        hasInput = false
        return open(input: false, nil, outputDevice, false) || open(input: false, nil, nil, false)
    }

    private func open(input: Bool, _ from: AudioDeviceID?, _ to: AudioDeviceID?, _ processing: Bool) -> Bool {
        var d = AudioComponentDescription(componentType: kAudioUnitType_Output, componentSubType: input ? kAudioUnitSubType_VoiceProcessingIO : to == nil ? kAudioUnitSubType_DefaultOutput : kAudioUnitSubType_HALOutput, componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
        guard let c = AudioComponentFindNext(nil, &d) else { return false }
        var u: AudioUnit?
        guard AudioComponentInstanceNew(c, &u) == noErr, let u else { return false }
        func set<T>(_ p: AudioUnitPropertyID, _ s: AudioUnitScope, _ e: AudioUnitElement, _ v: T) -> Bool { var v = v; return AudioUnitSetProperty(u, p, s, e, &v, UInt32(MemoryLayout<T>.size)) == noErr }
        if var to { _ = AudioUnitSetProperty(u, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &to, 4) }
        let me = Unmanaged.passUnretained(self).toOpaque()
        var ok = set(kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, OpusCodec.pcm(2))
        ok = set(kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, AURenderCallbackStruct(inputProc: { me, _, _, _, n, list in
            Unmanaged<Audio>.fromOpaque(me).takeUnretainedValue().render(Int(n), list!)
            return noErr
        }, inputProcRefCon: me)) && ok
        if input {
            if var from { _ = AudioUnitSetProperty(u, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 1, &from, 4) }
            _ = set(kAUVoiceIOProperty_BypassVoiceProcessing, kAudioUnitScope_Global, 1, UInt32(processing ? 0 : 1))
            // Leave the music alone.
            _ = set(kAUVoiceIOProperty_OtherAudioDuckingConfiguration, kAudioUnitScope_Global, 0, AUVoiceIOOtherAudioDuckingConfiguration(mEnableAdvancedDucking: false, mDuckingLevel: .min))
            ok = set(kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, OpusCodec.pcm(1)) && ok
            ok = set(kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 0, AURenderCallbackStruct(inputProc: { me, flags, time, _, n, _ in
                Unmanaged<Audio>.fromOpaque(me).takeUnretainedValue().capture(flags, time, n)
                return noErr
            }, inputProcRefCon: me)) && ok
        }
        unit = u
        if ok, AudioUnitInitialize(u) == noErr, AudioOutputUnitStart(u) == noErr { return true }
        unit = nil
        AudioComponentInstanceDispose(u)
        return false
    }

    func stop() {
        test?.cancel(); test = nil
        if let u = unit { AudioOutputUnitStop(u); AudioUnitUninitialize(u); AudioComponentInstanceDispose(u) }
        unit = nil
        lock.withLock { speakers = [:] }
        queue.async { [weak self] in self?.pending = []; self?.hang = 0 }
    }

    #if DEBUG
    /// Hums into the call instead of using the microphone, and plays nothing.
    func startTest() {
        stop()
        encoder = OpusCodec(channels: 1, bitrate: 64000)
        let t = DispatchSource.makeTimerSource(queue: queue)
        var phase: Float = 0, sink = [Float](repeating: 0, count: 1920)
        t.schedule(deadline: .now(), repeating: 0.02)
        t.setEventHandler { [weak self] in
            guard let self else { return }
            var s = [Float](repeating: 0, count: 960)
            for i in 0..<960 { s[i] = sin(phase) * 0.4; phase += 2 * .pi * 440 / 48000 }
            self.take(s)
            sink.withUnsafeMutableBytes { b in
                var l = AudioBufferList(mNumberBuffers: 1, mBuffers: .init(mNumberChannels: 2, mDataByteSize: UInt32(b.count), mData: b.baseAddress))
                self.render(960, &l)
            }
            self.played = max(self.played * 0.9, sink.reduce(0) { max($0, abs($1)) })
        }
        t.resume()
        test = t
    }
    private(set) var played: Float = 0
    #endif

    // MARK: The microphone

    private func capture(_ flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>, _ time: UnsafePointer<AudioTimeStamp>, _ n: UInt32) {
        guard let unit, n <= 8192 else { return }
        var list = AudioBufferList(mNumberBuffers: 1, mBuffers: .init(mNumberChannels: 1, mDataByteSize: n * 4, mData: captured))
        guard AudioUnitRender(unit, flags, time, 1, n, &list) == noErr else { return }
        let s = Array(UnsafeBufferPointer(start: captured, count: Int(n)))
        queue.async { [weak self] in self?.take(s) }
    }

    private func take(_ s: [Float]) {
        pending += s
        while pending.count >= 960 {
            var sum: Float = 0
            for i in 0..<960 { sum += pending[i] * pending[i] }
            level = max(-90, 10 * log10(sum / 960 + 1e-9))
            // Keep going for 300 ms after the last loud moment, so words don't lose their endings.
            hang = isMuted ? 0 : level > sensitivity ? 15 : max(0, hang - 1)
            let packet = pending.withUnsafeMutableBufferPointer { encoder?.encode($0.baseAddress!) }
            onPacket?(hang > 0 ? packet : nil)
            pending.removeFirst(960)
        }
    }

    // MARK: The speakers

    private func render(_ n: Int, _ list: UnsafeMutablePointer<AudioBufferList>) {
        guard let out = list.pointee.mBuffers.mData?.assumingMemoryBound(to: Float.self) else { return }
        memset(out, 0, n * 8)
        lock.withLockUnchecked {
            let mask = Speaker.size - 1
            for s in speakers.values {
                if !s.playing { guard s.write - s.read >= 2880 else { continue }; s.playing = true }
                let k = min(n, s.write - s.read)
                if !isDeafened, s.volume > 0 {
                    for i in 0..<k { let j = (s.read + i) & mask; out[i * 2] += s.ring[j * 2] * s.volume; out[i * 2 + 1] += s.ring[j * 2 + 1] * s.volume }
                }
                s.read += k
                if k < n { s.playing = false }
            }
        }
        for i in 0..<n * 2 { out[i] = max(-1, min(1, out[i])) }
    }

    func setVolume(_ v: Float, for id: UInt64) { lock.withLock { volumes[id] = v; speakers[id]?.volume = v } }

    func remove(_ id: UInt64) { lock.withLock { _ = speakers.removeValue(forKey: id) } }

    /// Whoever made a sound in the last fifth of a second.
    var talking: Set<UInt64> { lock.withLock { let now = Date(); return Set(speakers.filter { now.timeIntervalSince($0.value.heard) < 0.2 }.keys) } }

    private let arrivals = DispatchQueue(label: "arrivals", qos: .userInteractive)
    /// A packet from somebody.
    func receive(_ id: UInt64, _ packet: Data, _ seq: UInt16) { arrivals.async { [weak self] in self?.take(id, packet, seq) } }

    private func take(_ id: UInt64, _ packet: Data, _ seq: UInt16) {
        let s: Speaker = lock.withLockUnchecked {
            if let s = speakers[id] { return s }
            let s = Speaker()
            s.volume = volumes[id] ?? 1
            speakers[id] = s
            return s
        }
        if s.expected == nil { s.expected = seq }
        let ahead = Int(Int16(bitPattern: seq &- s.expected!))
        if abs(ahead) > 100 { s.held = [:]; s.expected = seq } else if ahead < 0 { return }
        s.held[seq] = packet
        while let e = s.expected {
            if let p = s.held.removeValue(forKey: e) { play(s, p); s.expected = e &+ 1; continue }
            // Wait for a straggler, but not for long.
            guard s.held.count > 3 else { break }
            write(s, nil, 960)
            s.expected = e &+ 1
        }
    }

    private func play(_ s: Speaker, _ p: Data) {
        let n = s.codec?.decode(p, into: scratch, room: 2880) ?? 0
        if p != Dave.silence { let now = Date(); lock.withLock { s.heard = now } }
        if n > 0 { write(s, scratch, n) }
    }

    private func write(_ s: Speaker, _ from: UnsafeMutablePointer<Float>?, _ n: Int) {
        lock.withLockUnchecked {
            let mask = Speaker.size - 1
            for i in 0..<n { let j = (s.write + i) & mask; s.ring[j * 2] = from?[i * 2] ?? 0; s.ring[j * 2 + 1] = from?[i * 2 + 1] ?? 0 }
            s.write += n
            // More than 200 ms behind: jump forward rather than lag for the rest of the call.
            if s.write - s.read > 9600 { s.read = s.write - 2880 }
        }
    }
}
