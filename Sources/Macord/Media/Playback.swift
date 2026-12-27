import AppKit
import AVFoundation

/// A silent, looping clip: how GIFs from the GIF picker are delivered. Pauses in the background.
final class MotionLayer: CALayer {
    private var player: AVPlayer?
    private var video: AVPlayerLayer?
    private var tokens: [NSObjectProtocol] = []

    /// `still` shows the first frame when animations are off, for clips that have no picture to stand in.
    init(_ url: String, still: Bool = false) {
        super.init()
        masksToBounds = true
        cornerCurve = .continuous
        guard Animator.enabled || still, let u = URL(string: url) else { return }
        let item = AVPlayerItem(url: u)
        item.preferredForwardBufferDuration = 2
        let p = AVPlayer(playerItem: item)
        p.isMuted = true
        p.preventsDisplaySleepDuringVideoPlayback = false
        p.allowsExternalPlayback = false
        player = p
        let v = AVPlayerLayer(player: p)
        v.videoGravity = .resizeAspectFill
        video = v
        addSublayer(v)
        let nc = NotificationCenter.default
        tokens = [
            nc.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak p] _ in p?.seek(to: .zero); if Animator.enabled { p?.play() } },
            nc.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak p] _ in p?.pause() },
            nc.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak p] _ in if Animator.enabled { p?.play() } },
        ]
        if NSApp.isActive, Animator.enabled { p.play() }
    }
    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError() }
    override func layoutSublayers() { super.layoutSublayers(); video?.frame = bounds }

    /// For the test console.
    var testState: String { String(format: "%@@%.1fs", video?.isReadyForDisplay ?? false ? "ready" : "empty", player?.currentTime().seconds ?? -1) }

    func stop() {
        tokens.forEach(NotificationCenter.default.removeObserver)
        tokens = []
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        video?.player = nil
        player = nil
    }
}

/// Plays voice messages and audio files, one at a time.
final class AudioPlayer: NSObject, AVAudioPlayerDelegate {
    static let shared = AudioPlayer()
    static let changed = Notification.Name("macord.audio")
    private var player: AVAudioPlayer?
    private(set) var current: Snowflake = 0
    private(set) var loading: Snowflake = 0

    var isPlaying: Bool { player?.isPlaying ?? false }
    var progress: Double { guard let p = player, p.duration > 0 else { return 0 }; return p.currentTime / p.duration }
    var time: Double { player?.currentTime ?? 0 }
    var length: Double { player?.duration ?? 0 }

    func toggle(_ a: Attachment) {
        if current == a.id, let player { if player.isPlaying { player.pause() } else { player.play() }; post(); return }
        stop()
        loading = a.id
        post()
        ImageLoader.shared.data(a.url) { d in
            let copy = d.map { Data($0) }
            DispatchQueue.main.async {
                guard self.loading == a.id else { return }
                self.loading = 0
                guard let copy, let p = try? AVAudioPlayer(data: copy) else { self.post(); Alert.show("Can't play this file", "macOS doesn't recognise the audio format."); return }
                p.delegate = self
                self.player = p
                self.current = a.id
                p.play()
                self.post()
            }
        }
    }

    func seek(_ f: Double) { player.map { $0.currentTime = $0.duration * f }; post() }
    func stop() { player?.stop(); player = nil; current = 0; post() }
    func audioPlayerDidFinishPlaying(_ p: AVAudioPlayer, successfully: Bool) { stop() }
    private func post() { NotificationCenter.default.post(name: AudioPlayer.changed, object: nil) }
}

/// The play button and waveform inside a message.
final class AudioView: NSView {
    private let attachment: Attachment
    private let bars: [CGFloat]
    private var timer: Timer?

    init(_ a: Attachment) {
        attachment = a
        let raw = a.waveform.flatMap { Data(base64Encoded: $0) }.map { [UInt8]($0) } ?? []
        let n = 46
        bars = raw.isEmpty ? [] : (0..<n).map { CGFloat(raw[$0 * raw.count / n]) / 255 }
        super.init(frame: .zero)
        NotificationCenter.default.addObserver(self, selector: #selector(changed), name: AudioPlayer.changed, object: nil)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Play \(a.displayName)")
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { timer?.invalidate() }
    override var isFlipped: Bool { true }

    @objc private func changed() {
        needsDisplay = true
        let playing = AudioPlayer.shared.current == attachment.id && AudioPlayer.shared.isPlaying
        if playing, timer == nil { timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in self?.needsDisplay = true } } else if !playing { timer?.invalidate(); timer = nil }
    }

    private var track: CGRect { CGRect(x: 50, y: attachment.waveform == nil ? 30 : 12, width: bounds.width - 104, height: attachment.waveform == nil ? 4 : 24) }

    override func draw(_ d: NSRect) {
        let p = AudioPlayer.shared
        let mine = p.current == attachment.id
        NSColor.controlAccentColor.setFill()
        NSBezierPath(ovalIn: CGRect(x: 9, y: 9, width: 30, height: 30)).fill()
        Theme.draw(symbol: p.loading == attachment.id ? "ellipsis" : mine && p.isPlaying ? "pause.fill" : "play.fill", in: CGRect(x: 9, y: 9, width: 30, height: 30), size: 12, color: .white)
        let f = mine ? p.progress : 0
        let t = track
        if bars.isEmpty {
            attachment.displayName.draw(in: CGRect(x: 50, y: 7, width: bounds.width - 100, height: 17), Theme.font(-1.5, .medium), Theme.text)
            Theme.strongFill.setFill()
            NSBezierPath(roundedRect: t, xRadius: 2, yRadius: 2).fill()
            NSColor.controlAccentColor.setFill()
            NSBezierPath(roundedRect: CGRect(x: t.minX, y: t.minY, width: t.width * f, height: t.height), xRadius: 2, yRadius: 2).fill()
        } else {
            let step = t.width / CGFloat(bars.count)
            for (i, b) in bars.enumerated() {
                (Double(i) / Double(bars.count) < f ? NSColor.controlAccentColor : .tertiaryLabelColor).setFill()
                let h = max(3, b * t.height)
                NSBezierPath(roundedRect: CGRect(x: t.minX + CGFloat(i) * step, y: t.midY - h / 2, width: step - 2, height: h), xRadius: 1.5, yRadius: 1.5).fill()
            }
        }
        let seconds = mine ? p.length - p.time : attachment.duration ?? 0
        if seconds > 0 { Theme.duration(seconds).draw(in: CGRect(x: bounds.width - 50, y: 17, width: 42, height: 15), Theme.mono(-3), Theme.secondary, align: .right) }
    }

    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        if AudioPlayer.shared.current == attachment.id, track.insetBy(dx: 0, dy: -10).contains(p) { AudioPlayer.shared.seek((p.x - track.minX) / track.width) } else { AudioPlayer.shared.toggle(attachment) }
    }
}
