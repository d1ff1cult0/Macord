import AppKit

/// Who's in the call, above the messages.
final class CallView: NSView {
    private var channel: Channel?
    private var tiles: [Tile] = []
    private let controls = NSStackView()
    private let status = NSTextField(labelWithString: "")
    private var join: TextButton!
    private var mic: IconButton!, ears: IconButton!, leave: IconButton!

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        join = TextButton("Join", prominent: false) { [weak self] in if let c = self?.channel { Voice.shared.join(c) } }
        func round(_ s: String, _ t: String, _ f: @escaping () -> Void) -> IconButton {
            let b = IconButton(s, t, size: 16, bordered: true, f)
            b.controlSize = .extraLarge
            b.borderShape = .circle
            return b
        }
        mic = round("mic.fill", "Mute") { Voice.shared.toggleMute() }
        ears = round("headphones", "Deafen") { Voice.shared.toggleDeafen() }
        leave = round("phone.down.fill", "Leave") { Voice.shared.leave() }
        leave.bezelColor = Theme.danger
        leave.contentTintColor = .white
        controls.spacing = 10
        [join, mic, ears, leave].forEach(controls.addArrangedSubview)
        status.font = Theme.font(-2)
        status.textColor = Theme.secondary
        status.alignment = .center
        addSubview(controls)
        addSubview(status)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    func preferredHeight(in s: CGSize) -> CGFloat { min(270, max(190, s.height * 0.32)) }

    func show(_ c: Channel?) { channel = c; refresh() }

    func refresh() {
        guard let c = channel else { tiles.forEach { $0.removeFromSuperview() }; tiles = []; return }
        let v = Voice.shared, inside = v.channel?.id == c.id
        join.isHidden = inside
        mic.isHidden = !inside; ears.isHidden = !inside; leave.isHidden = !inside
        mic.set(v.muted ? "mic.slash.fill" : "mic.fill", v.muted ? "Unmute" : "Mute", tint: v.muted ? Theme.danger : Theme.text, size: 16)
        ears.set(v.deafened ? "headphones.slash" : "headphones", v.deafened ? "Undeafen" : "Deafen", tint: v.deafened ? Theme.danger : Theme.text, size: 16)
        let people = Store.shared.occupants(c)
        status.stringValue = inside ? v.stateText : people.isEmpty ? "Nobody is here yet" : ""
        while tiles.count > people.count { tiles.removeLast().removeFromSuperview() }
        while tiles.count < people.count { let t = Tile(); addSubview(t); tiles.append(t) }
        for (t, p) in zip(tiles, people) { t.show(p.user, p.state, c) }
        needsLayout = true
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
            let w = min((area.width - CGFloat(k - 1) * 8) / CGFloat(k), ((area.height - (rows - 1) * 8) / rows) * 1.6, 230)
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
        private let avatar = AvatarView()
        private var user: User?, state: VoiceState?, channel: Channel?
        init() { super.init(frame: .zero); wantsLayer = true; addSubview(avatar) }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        func show(_ u: User, _ v: VoiceState, _ c: Channel) { user = u; state = v; channel = c; avatar.show(u, guild: c.guildID, pixels: 160); needsDisplay = true }
        override func layout() { super.layout(); let d = min(bounds.height * 0.5, 72); avatar.frame = CGRect(x: bounds.midX - d / 2, y: bounds.midY - d / 2 - 6, width: d, height: d) }
        override func draw(_ d: NSRect) {
            guard let u = user, let v = state, let c = channel else { return }
            Theme.fill.setFill()
            let p = NSBezierPath(roundedRect: bounds.insetBy(dx: 1.5, dy: 1.5), xRadius: 14, yRadius: 14)
            p.fill()
            if Voice.shared.isSpeaking(u.id) { NSColor.systemGreen.setStroke(); p.lineWidth = 3; p.stroke() }
            var x: CGFloat = 8
            if v.selfMute || v.mute { Theme.draw(symbol: "mic.slash.fill", in: CGRect(x: x, y: bounds.height - 22, width: 14, height: 16), size: 9, color: Theme.danger); x += 17 }
            if v.selfDeaf || v.deaf { Theme.draw(symbol: "headphones.slash", in: CGRect(x: x, y: bounds.height - 22, width: 14, height: 16), size: 9, color: Theme.danger); x += 17 }
            Store.shared.name(u, in: c.guildID).draw(in: CGRect(x: x, y: bounds.height - 22, width: bounds.width - x - 8, height: 16), Theme.font(-2.5, .medium), Theme.text, align: x == 8 ? .center : .left)
        }
        override func rightMouseDown(with e: NSEvent) { if let u = user, let c = channel { NSMenu.popUpContextMenu(Menus.user(u, guild: c.guildID, voice: c), with: e, for: self) } }
    }
}
