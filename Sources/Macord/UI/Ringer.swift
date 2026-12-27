import AppKit

/// Somebody's calling: a small window with a sound, on top of everything.
final class Ringer {
    static let shared = Ringer()
    private var panel: NSPanel?
    private var channel: Snowflake = 0
    private var timer: Timer?

    func start() {
        Store.shared.observe(self) { [weak self] c in
            switch c {
            case .call(let id): self?.changed(id)
            case .connection where !Store.shared.isReady: self?.hide()
            default: break
            }
        }
        Voice.shared.observe(self) { [weak self] in if let self, self.panel != nil, Voice.shared.channel?.id == self.channel { self.hide() } }
    }

    private func changed(_ id: Snowflake) {
        let s = Store.shared
        guard let me = s.me, let c = s.channels[id] else { return }
        let rings = s.calls[id]?.ringing.contains(me.id) ?? false
        if rings, panel == nil, Voice.shared.channel?.id != id { show(c) } else if !rings, id == channel { hide() }
    }

    private func show(_ c: Channel) {
        channel = c.id
        let avatar = AvatarView(size: 64)
        avatar.show(c)
        let name = NSTextField(labelWithString: Store.shared.title(c))
        name.font = .systemFont(ofSize: 15, weight: .semibold)
        name.lineBreakMode = .byTruncatingTail
        name.widthAnchor.constraint(lessThanOrEqualToConstant: 220).isActive = true
        let detail = NSTextField(labelWithString: "is calling you")
        detail.textColor = Theme.secondary
        func round(_ symbol: String, _ tip: String, _ color: NSColor, _ f: @escaping () -> Void) -> IconButton {
            let b = IconButton(symbol, tip, size: 17, bordered: true, f)
            b.controlSize = .extraLarge
            b.borderShape = .circle
            b.bezelColor = color
            b.contentTintColor = .white
            return b
        }
        let no = round("phone.down.fill", "Decline", Theme.danger) { [weak self] in
            API.shared.post("/channels/\(c.id)/call/stop-ringing")
            self?.hide()
        }
        let yes = round("phone.fill", "Answer", .systemGreen) { [weak self] in
            self?.hide()
            Navigator.shared?.show()
            Navigator.shared?.open(c)
            Voice.shared.join(c)
        }
        let buttons = NSStackView(views: [no, yes])
        buttons.spacing = 28
        let all = NSStackView(views: [avatar, name, detail, buttons])
        all.orientation = .vertical
        all.spacing = 4
        all.setCustomSpacing(10, after: avatar)
        all.setCustomSpacing(16, after: detail)
        all.edgeInsets = .init(top: 22, left: 34, bottom: 22, right: 34)
        let glass = NSGlassEffectView()
        glass.cornerRadius = 28
        glass.contentView = all
        let size = CGSize(width: max(230, all.fittingSize.width), height: all.fittingSize.height)
        let p = NSPanel(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.isReleasedWhenClosed = false
        p.level = .floating
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isMovableByWindowBackground = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.contentView = glass
        if let v = NSScreen.main?.visibleFrame { p.setFrameOrigin(CGPoint(x: v.maxX - size.width - 18, y: v.maxY - size.height - 18)) }
        p.orderFrontRegardless()
        panel = p
        guard Store.shared.status != .dnd else { return }
        Sound.ring.play()
        timer = Timer.scheduledTimer(withTimeInterval: 2.2, repeats: true) { _ in Sound.ring.play() }
    }

    private func hide() {
        timer?.invalidate(); timer = nil
        panel?.close(); panel = nil
        channel = 0
    }
}
