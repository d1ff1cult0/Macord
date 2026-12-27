import AppKit

/// A round picture with an optional status dot, or a server icon.
final class AvatarView: NSView {
    private let picture = ImageLayer()
    private var dot: CALayer?
    private var letters = ""
    private var tint = NSColor.systemGray
    private var round = true
    private var clicked: (() -> Void)?

    init(size: CGFloat? = nil, _ clicked: (() -> Void)? = nil) {
        self.clicked = clicked
        super.init(frame: .zero)
        wantsLayer = true
        layer!.addSublayer(picture)
        if let size { widthAnchor.constraint(equalToConstant: size).isActive = true; heightAnchor.constraint(equalToConstant: size).isActive = true }
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    func show(_ u: User, guild: Snowflake = 0, status: Status? = nil, pixels: Int = CDN.avatarPixels) {
        let m = Store.shared.guilds[guild]?.members[u.id]
        set(CDN.avatar(u, member: m, guild: guild, pixels: pixels), String(u.name.prefix(1)), Theme.placeholders[u.placeholder % 6], round: true, pixels: pixels)
        self.status = status
    }

    func show(_ c: Channel) {
        if c.type == .dm, let u = c.recipients.first.flatMap(Store.shared.user) { show(u, status: Store.shared.status(of: u.id)) } else {
            set(CDN.groupIcon(c), String(Store.shared.title(c).prefix(1)), .systemTeal, round: true)
            status = nil
        }
    }

    func show(_ g: Guild) {
        let initials = g.name.split(separator: " ").prefix(3).compactMap(\.first).map(String.init).joined()
        set(CDN.icon(g), initials, .systemGray, round: false, pixels: 96)
        status = nil
    }

    private func set(_ url: String?, _ letters: String, _ tint: NSColor, round: Bool, pixels: Int = CDN.avatarPixels) {
        self.letters = url == nil ? letters.uppercased() : ""
        self.tint = tint
        self.round = round
        picture.show(url, pixels: pixels, animated: false)
        picture.isHidden = url == nil
        needsLayout = true
        needsDisplay = true
    }

    var status: Status? {
        didSet {
            guard status != oldValue || dot == nil else { return }
            guard let status else { dot?.removeFromSuperlayer(); dot = nil; return }
            if dot == nil { dot = CALayer(); dot!.actions = ["backgroundColor": NSNull(), "position": NSNull(), "bounds": NSNull()]; layer!.addSublayer(dot!); needsLayout = true }
            paint(status)
        }
    }

    private func paint(_ s: Status) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let c = Theme.statusColor(s).cgColor
            let hollow = s == .offline || s == .invisible
            dot?.backgroundColor = hollow ? NSColor.windowBackgroundColor.cgColor : c
            dot?.borderColor = hollow ? c : NSColor.windowBackgroundColor.cgColor
        }
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); if let status { paint(status) } }

    override func layout() {
        super.layout()
        picture.frame = bounds
        picture.cornerRadius = round ? bounds.width / 2 : bounds.width * 0.3
        let d = max(9, bounds.width * 0.32)
        dot?.frame = CGRect(x: bounds.maxX - d + 1, y: bounds.maxY - d + 1, width: d, height: d)
        dot?.cornerRadius = d / 2
        dot?.borderWidth = 2
    }

    override func draw(_ r: NSRect) {
        guard !letters.isEmpty else { return }
        (round ? tint.withAlphaComponent(0.85) : Theme.strongFill).setFill()
        let radius = round ? bounds.width / 2 : bounds.width * 0.3
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        let size = bounds.width * (letters.count > 2 ? 0.3 : letters.count == 2 ? 0.36 : 0.44)
        letters.draw(in: CGRect(x: 0, y: bounds.midY - size * 0.62, width: bounds.width, height: size * 1.4), .systemFont(ofSize: size, weight: .semibold), round ? .white : Theme.text, align: .center, truncate: .byClipping)
    }

    override func mouseDown(with e: NSEvent) { if let clicked { clicked() } else { super.mouseDown(with: e) } }
}

/// A table with the settings every list here uses.
final class ListTable: NSTableView {
    var menuFor: ((Int) -> NSMenu?)?
    var clicked: ((Int) -> Void)?
    private var tracking: NSTrackingArea?
    private(set) var hoverRow = -1 { didSet { if oldValue != hoverRow { for r in [oldValue, hoverRow] where r >= 0 && r < numberOfRows { (view(atColumn: 0, row: r, makeIfNecessary: false) as? HoverCell)?.hovering = r == hoverRow } } } }

    init() {
        super.init(frame: .zero)
        addTableColumn(NSTableColumn(identifier: .init("c")))
        headerView = nil
        backgroundColor = .clear
        style = .plain
        intercellSpacing = .zero
        selectionHighlightStyle = .none
        focusRingType = .none
        usesAutomaticRowHeights = false
        refusesFirstResponder = true
        target = self
        action = #selector(fire)
    }
    required init?(coder: NSCoder) { fatalError() }

    func scrolling(insets: NSEdgeInsets? = nil) -> NSScrollView {
        let s = NSScrollView()
        s.documentView = self
        s.drawsBackground = false
        s.hasVerticalScroller = true
        s.autohidesScrollers = true
        s.scrollerStyle = .overlay
        if let insets { s.automaticallyAdjustsContentInsets = false; s.contentInsets = insets }
        return s
    }

    @objc private func fire() { if clickedRow >= 0 { clicked?(clickedRow) } }
    override func menu(for e: NSEvent) -> NSMenu? { let r = row(at: convert(e.locationInWindow, from: nil)); return r >= 0 ? menuFor?(r) : nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if tracking == nil { tracking = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self); addTrackingArea(tracking!) }
    }
    override func mouseMoved(with e: NSEvent) { hoverRow = row(at: convert(e.locationInWindow, from: nil)) }
    override func mouseExited(with e: NSEvent) { hoverRow = -1 }
    override func reloadData() { hoverRow = -1; super.reloadData() }
}

class HoverCell: NSView {
    var hovering = false { didSet { if oldValue != hovering { needsDisplay = true; hoverChanged() } } }
    func hoverChanged() {}
    override var isFlipped: Bool { true }

    init(_ id: String) { super.init(frame: .zero); identifier = .init(id); wantsLayer = true; layerContentsRedrawPolicy = .onSetNeedsDisplay }
    required init?(coder: NSCoder) { fatalError() }
    override func setFrameSize(_ s: NSSize) { if s != frame.size { needsDisplay = true }; super.setFrameSize(s) }

    func background(selected: Bool, _ r: CGRect, radius: CGFloat = 9) {
        guard selected || hovering else { return }
        (selected ? NSColor.controlAccentColor.withAlphaComponent(isDark ? 0.35 : 0.2) : Theme.fill).setFill()
        NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill()
    }
}
