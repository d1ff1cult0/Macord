import AVFoundation
import AppKit

/// Who's in the call, above the messages.
final class CallView: NSView {
    private var channel: Channel?
    private var tiles: [Tile] = []
    private let controls = NSStackView()
    private let status = NSTextField(labelWithString: "")
    private var join: TextButton!
    private var mic: IconButton!, ears: IconButton!, camera: IconButton!, share: IconButton!, sounds: IconButton!, hand: IconButton!, stage: IconButton!, leave: IconButton!
    /// The picture that fills the view, after a click on it.
    private var focus: Voice.Picture?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        join = TextButton("Join", prominent: false) { [weak self] in if let c = self?.channel { Voice.shared.join(c) } }
        func round(_ s: String, _ t: String, _ f: @escaping () -> Void) -> IconButton {
            let b = IconButton(s, t, size: 16, bordered: true, f)
            return b
        }
        mic = round("mic.fill", "Mute") { Voice.shared.toggleMute() }
        ears = round("headphones", "Deafen") { Voice.shared.toggleDeafen() }
        camera = round("video.fill", "Turn On Camera") { Voice.shared.toggleCamera() }
        share = round("rectangle.inset.filled.and.person.filled", "Share Your Screen") { Voice.shared.toggleShare() }
        sounds = round("speaker.wave.2.bubble.fill", "Soundboard") { [weak self] in if let self, let c = self.channel { SoundboardView.show(for: c, from: self.sounds) } }
        hand = round("hand.raised.fill", "Ask to Speak") { [weak self] in self?.handPressed() }
        stage = round("dot.radiowaves.left.and.right", "Stage") { [weak self] in self?.stagePressed() }
        leave = round("phone.down.fill", "Leave") { Voice.shared.leave() }
        leave.bezelColor = Theme.danger
        leave.contentTintColor = .white
        controls.spacing = 10
        controls.frame = CGRect(x: 0, y: 0, width: 500, height: 44)
        [join, mic, ears, camera, share, sounds, hand, stage, leave].forEach(controls.addArrangedSubview)
        status.font = Theme.font(-2)
        status.textColor = Theme.secondary
        status.alignment = .center
        let back = Panel(Theme.base)
        back.frame = bounds
        back.autoresizingMask = [.width, .height]
        addSubview(back)
        addSubview(controls)
        addSubview(status)
        Voice.shared.observeSpeaking(self) { [weak self] in self?.tiles.forEach { $0.needsDisplay = true } }
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    private var showsPictures: Bool { tiles.contains { $0.isPicture } }
    func preferredHeight(in s: CGSize) -> CGFloat { showsPictures ? max(300, s.height * 0.62) : min(270, max(190, s.height * 0.32)) }

    func show(_ c: Channel?) {
        if c?.id != channel?.id { focus = nil }
        channel = c
        refresh()
    }

    /// Stops downloading video when nobody's looking.
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if window == nil { tiles.forEach { $0.clear() } } }

    func refresh() {
        guard let c = channel else { tiles.forEach { $0.clear(); $0.removeFromSuperview() }; tiles = []; return }
        let v = Voice.shared, inside = v.channel?.id == c.id, me = Store.shared.me?.id
        join.isHidden = inside
        for b in [mic!, ears!, camera!, share!, leave!] { b.isHidden = !inside }
        mic.set(v.muted ? "mic.slash.fill" : "mic.fill", v.muted ? "Unmute" : "Mute", tint: v.muted ? Theme.danger : Theme.text, size: 16)
        ears.set(v.deafened ? "headphones.slash" : "headphones", v.deafened ? "Undeafen" : "Deafen", tint: v.deafened ? Theme.danger : Theme.text, size: 16)
        camera.set(v.camera == nil ? "video.fill" : "video.slash.fill", v.camera == nil ? "Turn On Camera" : "Turn Off Camera", tint: v.camera == nil ? Theme.text : .systemGreen, size: 16)
        share.set("rectangle.inset.filled.and.person.filled", v.isSharing ? "Stop Sharing" : "Share Your Screen", tint: v.isSharing ? .systemGreen : Theme.text, size: 16)
        let onStage = c.type == .stage, place = v.place, mayRun = Store.shared.can(Permission.stage, in: c)
        sounds.isHidden = !inside || onStage || c.guildID == 0 || !Store.shared.can(Permission.soundboard, in: c)
        stage.isHidden = !onStage || !mayRun
        hand.isHidden = !inside || !onStage
        if onStage {
            let live = Store.shared.guilds[c.guildID]?.stages[c.id] != nil
            stage.set("dot.radiowaves.left.and.right", live ? "Topic and Ending" : "Start the Stage", tint: live ? .systemGreen : Theme.text, size: 16)
            switch place {
            case .speaker: hand.set("arrow.down.circle.fill", "Move to the Audience", tint: Theme.text, size: 16)
            case .asking: hand.set("hand.raised.slash.fill", "Lower Your Hand", tint: .systemGreen, size: 16)
            case .invited: hand.set("mic.badge.plus", "Start Speaking", tint: .systemGreen, size: 16)
            case .audience: mayRun ? hand.set("mic.badge.plus", "Start Speaking", tint: Theme.text, size: 16) : hand.set("hand.raised.fill", "Ask to Speak", tint: Theme.text, size: 16)
            }
            hand.isEnabled = place != .audience || mayRun || Store.shared.can(Permission.askToSpeak, in: c)
            // The audience can't be heard or seen.
            for b in [mic!, camera!, share!] where place != .speaker { b.isHidden = true }
        }
        var people = Store.shared.occupants(c)
        if onStage { people = people.filter { !$0.state.suppress } + people.filter { $0.state.suppress && $0.state.raised } + people.filter { $0.state.suppress && !$0.state.raised } }
        var text = inside ? v.stateText : people.isEmpty ? "Nobody is here yet" : ""
        if inside, v.isConnected {
            if v.isPrivate { text += " · End-to-end encrypted" }
            if v.isSharing { text += v.viewers == 0 ? " · Sharing your screen" : " · \(v.viewers) watching your screen" }
        }
        if onStage {
            let listening = people.filter { $0.state.suppress }.count
            if let t = Store.shared.guilds[c.guildID]?.stages[c.id], !t.isEmpty { text = "“\(t)”" + (text.isEmpty ? "" : " · " + text) }
            if !people.isEmpty { text += "\(text.isEmpty ? "" : " · ")\(people.count - listening) speaking, \(listening) listening" }
        }
        status.stringValue = text
        status.toolTip = v.code.map { "Verification code, the same for everybody here:\n" + $0 }

        var wanted: [(User, VoiceState, Tile.Kind)] = []
        for p in people {
            if p.state.stream, p.user.id != me, inside { wanted.append((p.user, p.state, v.isWatching(p.user.id) ? .stream : .offer)) }
            wanted.append((p.user, p.state, inside && v.cameras[p.user.id] != nil ? .camera : p.user.id == me && v.camera != nil ? .mirror : .person))
        }
        if let f = focus {
            if let k = wanted.first(where: { $0.0.id == f.user && ($0.2 == .camera && f.kind == .camera || $0.2 == .stream && f.kind == .stream) }) { wanted = [k] } else { focus = nil }
        }
        while tiles.count > wanted.count { let t = tiles.removeLast(); t.clear(); t.removeFromSuperview() }
        while tiles.count < wanted.count {
            let t = Tile()
            t.onClick = { [weak self] p in guard let self else { return }; self.focus = self.focus == nil ? p : nil; self.refresh() }
            addSubview(t)
            tiles.append(t)
        }
        let had = tall
        for (t, w) in zip(tiles, wanted) { t.show(w.0, w.1, c, w.2) }
        tall = showsPictures
        if tall != had { superview?.needsLayout = true }
        needsLayout = true
    }
    private var tall = false

    private func handPressed() {
        guard let c = channel else { return }
        let v = Voice.shared
        switch v.place {
        case .speaker: v.speak(false)
        case .asking: v.raiseHand(false)
        case .invited: v.speak(true)
        case .audience: if Store.shared.can(Permission.stage, in: c) { v.speak(true) } else { v.raiseHand(true) }
        }
    }

    private func stagePressed() {
        guard let c = channel else { return }
        let topic = Store.shared.guilds[c.guildID]?.stages[c.id]
        let ask = { Alert.ask(topic == nil ? "Start the stage" : "Change the topic", "What is it about?", value: topic ?? "", button: topic == nil ? "Start" : "Save") { t in if !t.isEmpty { Actions.stage(c, topic: t, live: topic != nil) } } }
        guard topic != nil else { ask(); return }
        NSMenu.of([MenuItem("Change Topic…", "pencil") { ask() }, MenuItem("End Stage…", "stop.circle", danger: true) {
            Alert.confirm("End this stage?", "Everyone in the audience leaves the channel.", "End Stage") { Actions.endStage(c) }
        }]).popUp(positioning: nil, at: CGPoint(x: 0, y: stage.bounds.maxY + 4), in: stage)
    }

    override func layout() {
        super.layout()
        let size = controls.fittingSize
        controls.frame = CGRect(x: (bounds.width - size.width) / 2, y: bounds.height - size.height - 12, width: size.width, height: size.height)
        let area = CGRect(x: 16, y: 8, width: bounds.width - 32, height: controls.frame.minY - 34)
        status.frame = CGRect(x: 16, y: controls.frame.minY - 22, width: bounds.width - 32, height: 16)
        guard !tiles.isEmpty else { return }
        // The row count that makes the tiles largest.
        let n = CGFloat(tiles.count)
        var best = (w: CGFloat(0), columns: 1)
        for k in 1...tiles.count {
            let rows = ceil(n / CGFloat(k))
            let w = min((area.width - CGFloat(k - 1) * 8) / CGFloat(k), ((area.height - (rows - 1) * 8) / rows) * 1.6, showsPictures ? 2000 : 230)
            if w > best.w { best = (w, k) }
        }
        let h = best.w / 1.6, rows = ceil(n / CGFloat(best.columns))
        let top = area.midY - (rows * h + (rows - 1) * 8) / 2
        for (i, t) in tiles.enumerated() {
            let r = i / best.columns, inRow = min(best.columns, tiles.count - r * best.columns)
            let left = area.midX - (CGFloat(inRow) * best.w + CGFloat(inRow - 1) * 8) / 2
            t.frame = CGRect(x: left + CGFloat(i % best.columns) * (best.w + 8), y: top + CGFloat(r) * (h + 8), width: best.w, height: h)
        }
    }

    private final class Tile: NSView {
        enum Kind { case person, camera, mirror, stream, offer }
        private let avatar = AvatarView()
        private var watch: TextButton?
        private var user: User?, state: VoiceState?, channel: Channel?
        private var kind = Kind.person
        private var screen: CALayer?
        private var picture: Voice.Picture?
        var onClick: ((Voice.Picture) -> Void)?
        var isPicture: Bool { screen != nil }

        init() { super.init(frame: .zero); wantsLayer = true; addSubview(avatar) }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }

        func clear() {
            screen?.removeFromSuperlayer()
            screen = nil
            if let picture { Voice.shared.hide(picture) }
            picture = nil
        }

        func show(_ u: User, _ v: VoiceState, _ c: Channel, _ k: Kind) {
            if u.id != user?.id || k != kind { clear() }
            user = u; state = v; channel = c; kind = k
            avatar.show(u, guild: c.guildID, pixels: 160)
            let want: Voice.Picture? = k == .camera ? .init(user: u.id, kind: .camera) : k == .stream ? .init(user: u.id, kind: .stream) : nil
            let layer: CALayer?
            if let want { layer = Voice.shared.picture(want) } else if k == .mirror, let s = Voice.shared.camera?.session {
                if screen != nil { layer = screen } else {
                    let p = AVCaptureVideoPreviewLayer(session: s)
                    p.videoGravity = .resizeAspect
                    p.cornerRadius = 14
                    p.masksToBounds = true
                    layer = p
                }
            } else { layer = nil }
            if layer !== screen { screen?.removeFromSuperlayer(); screen = layer; if let layer { self.layer!.addSublayer(layer) } }
            picture = layer == nil ? nil : want
            avatar.isHidden = screen != nil
            if k == .offer, watch == nil {
                watch = TextButton("Watch Stream", prominent: true) { [weak self] in if let u = self?.user { Voice.shared.watch(u.id) } }
                addSubview(watch!)
            }
            watch?.isHidden = k != .offer
            needsLayout = true
            needsDisplay = true
        }

        override func layout() {
            super.layout()
            let d = min(bounds.height * 0.5, 72)
            avatar.frame = CGRect(x: bounds.midX - d / 2, y: bounds.midY - d / 2 - (kind == .offer ? 18 : 6), width: d, height: d)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            screen?.frame = CGRect(x: 3, y: 3, width: bounds.width - 6, height: bounds.height - 28)
            CATransaction.commit()
            if let w = watch { let s = w.fittingSize; w.frame = CGRect(x: bounds.midX - s.width / 2, y: min(avatar.frame.maxY + 6, bounds.height - 24 - s.height), width: s.width, height: s.height) }
        }

        override func draw(_ d: NSRect) {
            guard let u = user, let v = state, let c = channel else { return }
            Theme.fill.setFill()
            let p = NSBezierPath(roundedRect: bounds.insetBy(dx: 1.5, dy: 1.5), xRadius: 14, yRadius: 14)
            p.fill()
            let shared = kind == .stream || kind == .offer
            if !shared, Voice.shared.isSpeaking(u.id) { NSColor.systemGreen.setStroke(); p.lineWidth = 3; p.stroke() }
            var x: CGFloat = 8
            if shared { Theme.draw(symbol: "display", in: CGRect(x: x, y: bounds.height - 22, width: 16, height: 16), size: 9, color: Theme.danger); x += 19 }
            if !shared, v.selfMute || v.mute { Theme.draw(symbol: "mic.slash.fill", in: CGRect(x: x, y: bounds.height - 22, width: 14, height: 16), size: 9, color: Theme.danger); x += 17 }
            if !shared, v.selfDeaf || v.deaf { Theme.draw(symbol: "headphones.slash", in: CGRect(x: x, y: bounds.height - 22, width: 14, height: 16), size: 9, color: Theme.danger); x += 17 }
            if c.type == .stage, !shared, v.suppress { Theme.draw(symbol: v.raised ? "hand.raised.fill" : "ear", in: CGRect(x: x, y: bounds.height - 22, width: 14, height: 16), size: 9, color: v.raised ? .systemGreen : Theme.secondary); x += 17 }
            let name = Store.shared.name(u, in: c.guildID)
            (shared ? name + "’s screen" : name).draw(in: CGRect(x: x, y: bounds.height - 22, width: bounds.width - x - 8, height: 16), Theme.font(-2.5, .medium), Theme.text, align: x == 8 ? .center : .left)
        }

        override func mouseUp(with e: NSEvent) { if let picture { onClick?(picture) } }

        override func rightMouseDown(with e: NSEvent) {
            guard let u = user, let c = channel else { return }
            if kind == .stream { NSMenu.popUpContextMenu(NSMenu.of([MenuItem("Stop Watching", "xmark") { Voice.shared.unwatch(u.id) }, Menus.VolumeItem(u.id)]), with: e, for: self); return }
            NSMenu.popUpContextMenu(Menus.user(u, guild: c.guildID, voice: c), with: e, for: self)
        }
    }
}
