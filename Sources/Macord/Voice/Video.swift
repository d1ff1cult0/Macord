import AVFoundation
import AppKit
import ScreenCaptureKit
import VideoToolbox

/// Shows H.264 as it comes in. The decoder is the Mac's own, in hardware.
final class Screen: CALayer {
    private let display = AVSampleBufferDisplayLayer()
    private var format: CMVideoFormatDescription?
    private var sps = Data(), pps = Data()
    /// The picture broke, or was never there.
    var onTrouble: (() -> Void)?
    /// On the main thread, with the picture's size.
    var onSize: ((CGSize) -> Void)?
    private(set) var frames = 0

    override init() { super.init(); setup() }
    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError() }
    private func setup() {
        display.videoGravity = .resizeAspect
        display.backgroundColor = .black
        addSublayer(display)
        masksToBounds = true
        cornerRadius = 14
    }
    override func layoutSublayers() { CATransaction.begin(); CATransaction.setDisableActions(true); display.frame = bounds; CATransaction.commit() }

    /// Call from one queue.
    func show(_ frame: Data) {
        var body = Data(capacity: frame.count + 16)
        for u in H264.units(frame) {
            switch frame[u.lowerBound] & 31 {
            case 7: if frame[u] != sps { sps = Data(frame[u]); format = nil }
            case 8: if frame[u] != pps { pps = Data(frame[u]); format = nil }
            case 1, 5: body = body.u32(UInt32(u.count)); body += frame[u]
            default: break
            }
        }
        if format == nil, !sps.isEmpty, !pps.isEmpty {
            sps.withUnsafeBytes { (a: UnsafeRawBufferPointer) in pps.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
                let list = [a.bindMemory(to: UInt8.self).baseAddress!, b.bindMemory(to: UInt8.self).baseAddress!], sizes = [a.count, b.count]
                CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: nil, parameterSetCount: 2, parameterSetPointers: list, parameterSetSizes: sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &format)
            } }
            if let format { let d = CMVideoFormatDescriptionGetDimensions(format); DispatchQueue.main.async { self.onSize?(CGSize(width: Int(d.width), height: Int(d.height))) } }
        }
        guard let format, !body.isEmpty else { if format == nil { onTrouble?() }; return }
        var block: CMBlockBuffer?, sample: CMSampleBuffer?
        let n = body.count
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: n, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: n, flags: 0, blockBufferOut: &block) == noErr, let block else { return }
        _ = body.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: n) }
        var size = n
        guard CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample) == noErr, let sample else { return }
        if let a = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true), CFArrayGetCount(a) > 0 {
            let d = unsafeBitCast(CFArrayGetValueAtIndex(a, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(d, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(), Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        let r = display.sampleBufferRenderer
        if r.status == .failed || r.requiresFlushToResumeDecoding { r.flush(); onTrouble?() }
        r.enqueue(sample)
        frames += 1
    }
}

/// Turns pictures into H.264, in hardware.
final class VideoEncoder {
    var onFrame: ((Data, UInt32) -> Void)?
    private var session: VTCompressionSession?
    private var size = (0, 0)
    private var wantsKeyframe = true
    private let fps: Int, bitrate: Int
    private let lock = NSLock()

    init(fps: Int, bitrate: Int) { self.fps = fps; self.bitrate = bitrate }
    deinit { if let session { VTCompressionSessionInvalidate(session) } }

    func keyframe() { lock.lock(); wantsKeyframe = true; lock.unlock() }

    func encode(_ image: CVImageBuffer, _ time: CMTime) {
        let w = CVPixelBufferGetWidth(image), h = CVPixelBufferGetHeight(image)
        if session == nil || size != (w, h) {
            if let session { VTCompressionSessionInvalidate(session) }
            session = nil
            size = (w, h)
            let spec = [kVTVideoEncoderSpecification_EnableLowLatencyRateControl: true] as CFDictionary
            guard VTCompressionSessionCreate(allocator: nil, width: Int32(w), height: Int32(h), codecType: kCMVideoCodecType_H264, encoderSpecification: spec, imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &session) == noErr, let s = session else { return }
            for (k, v) in [(kVTCompressionPropertyKey_RealTime, true), (kVTCompressionPropertyKey_AllowFrameReordering, false), (kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_ConstrainedBaseline_AutoLevel), (kVTCompressionPropertyKey_AverageBitRate, bitrate), (kVTCompressionPropertyKey_ExpectedFrameRate, fps), (kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, 10)] as [(CFString, Any)] { VTSessionSetProperty(s, key: k, value: v as CFTypeRef) }
            keyframe()
        }
        guard let session else { return }
        lock.lock()
        let force = wantsKeyframe
        wantsKeyframe = false
        lock.unlock()
        let stamp = UInt32(truncatingIfNeeded: Int64(time.seconds * 90000))
        VTCompressionSessionEncodeFrame(session, imageBuffer: image, presentationTimeStamp: time, duration: .invalid, frameProperties: force ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil, infoFlagsOut: nil) { [weak self] status, _, sample in
            guard status == noErr, let sample, let d = VideoEncoder.stream(sample) else { return }
            self?.onFrame?(d, stamp)
        }
    }

    /// With start codes, and the parameter sets in front of every keyframe.
    private static func stream(_ s: CMSampleBuffer) -> Data? {
        guard let block = CMSampleBufferGetDataBuffer(s) else { return nil }
        let n = CMBlockBufferGetDataLength(block)
        var raw = Data(count: n), out = Data(capacity: n + 64), key = false
        _ = raw.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: n, destination: $0.baseAddress!) }
        var i = 0
        while i + 4 < n {
            let size = raw[i..<i + 4].reduce(0) { $0 << 8 | Int($1) }
            guard size > 0, i + 4 + size <= n else { break }
            let type = raw[i + 4] & 31
            if type == 5 { key = true }
            if type == 1 || type == 5 { out += H264.start; out += raw[(i + 4)..<(i + 4 + size)] }
            i += 4 + size
        }
        guard key, let f = CMSampleBufferGetFormatDescription(s) else { return out }
        var head = Data()
        for k in 0..<2 {
            var p: UnsafePointer<UInt8>?, size = 0
            guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(f, parameterSetIndex: k, parameterSetPointerOut: &p, parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr, let p else { return nil }
            head += H264.start
            head.append(p, count: size)
        }
        return head + out
    }
}

final class Camera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    let encoder = VideoEncoder(fps: 30, bitrate: 2_000_000)

    init?(_ device: AVCaptureDevice) {
        super.init()
        guard let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else { return nil }
        session.sessionPreset = session.canSetSessionPreset(.hd1280x720) ? .hd1280x720 : .high
        session.addInput(input)
        let out = AVCaptureVideoDataOutput()
        out.alwaysDiscardsLateVideoFrames = true
        out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
        out.setSampleBufferDelegate(self, queue: DispatchQueue(label: "camera"))
        guard session.canAddOutput(out) else { return nil }
        session.addOutput(out)
        DispatchQueue.global().async { [session] in session.startRunning() }
    }
    func stop() { DispatchQueue.global().async { [session] in session.stopRunning() } }
    func captureOutput(_ o: AVCaptureOutput, didOutput s: CMSampleBuffer, from c: AVCaptureConnection) { if let i = CMSampleBufferGetImageBuffer(s) { encoder.encode(i, CMSampleBufferGetPresentationTimeStamp(s)) } }
}

/// Shares a window or display that the user points out in macOS's own picker.
final class ScreenShare: NSObject, SCContentSharingPickerObserver, SCStreamOutput, SCStreamDelegate {
    let encoder = VideoEncoder(fps: 30, bitrate: 3_500_000)
    var onStart: ((Int, Int) -> Void)?
    var onEnd: (() -> Void)?
    /// 20 ms of the shared app's sound as Opus.
    var onSound: ((Data) -> Void)?
    private var stream: SCStream?
    private let queue = DispatchQueue(label: "screen", qos: .userInteractive)
    private let opus = OpusCodec(channels: 2, bitrate: 128_000)
    private var pending: [Float] = []

    func pick() {
        let p = SCContentSharingPicker.shared
        p.add(self)
        p.isActive = true
        p.present()
    }

    func contentSharingPicker(_ p: SCContentSharingPicker, didCancelFor s: SCStream?) { DispatchQueue.main.async { if self.stream == nil { self.stop(); self.onEnd?() } } }
    func contentSharingPickerStartDidFailWithError(_ e: Error) { DispatchQueue.main.async { self.stop(); self.onEnd?(); Alert.show("Couldn't share your screen", e.localizedDescription) } }

    func contentSharingPicker(_ p: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for s: SCStream?) {
        if let stream { stream.updateContentFilter(filter); return }
        let c = SCStreamConfiguration()
        // 720p at 30 frames is what Discord allows without Nitro.
        let w = filter.contentRect.width * CGFloat(filter.pointPixelScale), h = filter.contentRect.height * CGFloat(filter.pointPixelScale)
        let k = min(1, 1280 / max(w, 1), 720 / max(h, 1))
        c.width = max(16, Int(w * k) & ~1)
        c.height = max(16, Int(h * k) & ~1)
        c.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        c.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        c.queueDepth = 4
        c.capturesAudio = true
        c.excludesCurrentProcessAudio = true
        c.sampleRate = 48000
        c.channelCount = 2
        let s = SCStream(filter: filter, configuration: c, delegate: self)
        do {
            try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
            try s.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        } catch { contentSharingPickerStartDidFailWithError(error); return }
        stream = s
        s.startCapture { e in
            if let e { self.contentSharingPickerStartDidFailWithError(e) } else { DispatchQueue.main.async { self.onStart?(c.width, c.height) } }
        }
    }

    func stream(_ s: SCStream, didStopWithError e: Error) { DispatchQueue.main.async { self.stop(); self.onEnd?() } }

    func stream(_ s: SCStream, didOutputSampleBuffer b: CMSampleBuffer, of type: SCStreamOutputType) {
        if type == .screen { if let i = CMSampleBufferGetImageBuffer(b) { encoder.encode(i, CMSampleBufferGetPresentationTimeStamp(b)) }; return }
        guard type == .audio else { return }
        try? b.withAudioBufferList { l, _ in
            // Two channels, one after the other.
            guard l.count == 2, let a = l[0].mData?.assumingMemoryBound(to: Float.self), let c = l[1].mData?.assumingMemoryBound(to: Float.self) else { return }
            for i in 0..<Int(l[0].mDataByteSize / 4) { pending.append(a[i]); pending.append(c[i]) }
        }
        while pending.count >= 1920 {
            if let p = pending.withUnsafeMutableBufferPointer({ opus?.encode($0.baseAddress!) }) { onSound?(p) }
            pending.removeFirst(1920)
        }
    }

    func stop() {
        let p = SCContentSharingPicker.shared
        p.remove(self)
        p.isActive = false
        stream?.stopCapture { _ in }
        stream = nil
    }
}
