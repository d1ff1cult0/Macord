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
            let pair = c.icon == nil ? c.recipients.prefix(2).compactMap(Store.shared.user) : []
            if pair.count == 2 { letters = ""; show(pair: pair) }
        }
    }

    func show(_ g: Guild) {
        let initials = g.name.split(separator: " ").prefix(3).compactMap(\.first).map(String.init).joined()
        set(CDN.icon(g), initials, .systemGray, round: false, pixels: 96)
        status = nil
    }

    /// Two overlapping faces, for groups without a picture.
    private func show(pair: [User]) {
        if duo.isEmpty { for _ in 0..<2 { let v = AvatarView(); addSubview(v); duo.append(v) } }
        for (v, u) in zip(duo, pair) { v.show(u); v.isHidden = false }
        needsLayout = true
    }
    private var duo: [AvatarView] = []

    private func set(_ url: String?, _ letters: String, _ tint: NSColor, round: Bool, pixels: Int = CDN.avatarPixels) {
        duo.forEach { $0.isHidden = true }
        self.letters = url == nil ? letters.uppercased() : ""
        self.tint = tint
        self.round = round
        picture.show(url, pixels: pixels, animated: false)
        picture.isHidden = url == nil
        needsLayout = true
        needsDisplay = true
    }

    /// On the darker panels, so the gap around the dot matches.
    var isOnBase = false
    var status: Status? {
        didSet {
            guard status != oldValue || dot == nil else { return }
            guard let status else { dot?.removeFromSuperlayer(); dot = nil; return }
            if dot == nil { dot = CALayer(); dot!.actions = ["contents": NSNull(), "position": NSNull(), "bounds": NSNull()]; layer!.addSublayer(dot!); needsLayout = true }
            paint(status)
        }
    }

    private func paint(_ s: Status) { dot?.contents = StatusMark.image(s, dark: isDark, base: isOnBase) }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); if let status { paint(status) } }

    override func layout() {
        super.layout()
        picture.frame = bounds
        if duo.count == 2 {
            let k = bounds.width * 0.66
            duo[0].frame = CGRect(x: 0, y: 0, width: k, height: k)
            duo[1].frame = CGRect(x: bounds.width - k, y: bounds.height - k, width: k, height: k)
        }
        picture.cornerRadius = round ? bounds.width / 2 : bounds.width * 0.3
        let d = max(10, bounds.width * 0.44)
        dot?.frame = CGRect(x: bounds.maxX - d + 3, y: bounds.maxY - d + 3, width: d, height: d)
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

    func background(selected: Bool, _ r: CGRect, radius: CGFloat = 8) {
        guard selected || hovering else { return }
        (selected ? NSColor.secondarySystemFill : Theme.fill).setFill()
        NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill()
    }
}

/// The little status shapes: a disc, a moon, a "no entry" sign and a ring. Drawn once and shared.
enum StatusMark {
    private static var cache: [Int: CGImage] = [:]

    static func image(_ s: Status, dark: Bool, base: Bool = false) -> CGImage? {
        let key = Int(s.rawValue) * 4 + (dark ? 1 : 0) + (base ? 2 : 0)
        if let i = cache[key] { return i }
        let n: CGFloat = 36
        guard let c = CGContext(data: nil, width: Int(n), height: Int(n), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
            let back = (base ? Theme.base : Theme.chat).cgColor
            let r = CGRect(x: 6, y: 6, width: n - 12, height: n - 12)
            c.setFillColor(back)
            c.fillEllipse(in: CGRect(x: 0, y: 0, width: n, height: n))
            c.setFillColor(Theme.statusColor(s).cgColor)
            c.fillEllipse(in: r)
            c.setFillColor(back)
            switch s {
            case .idle: c.fillEllipse(in: CGRect(x: 1, y: 13, width: 19, height: 19))
            case .dnd: c.addPath(CGPath(roundedRect: CGRect(x: 11, y: 15.5, width: 14, height: 5), cornerWidth: 2.5, cornerHeight: 2.5, transform: nil)); c.fillPath()
            case .offline, .invisible: c.fillEllipse(in: r.insetBy(dx: 6, dy: 6))
            default: break
            }
        }
        cache[key] = c.makeImage()
        return cache[key]
    }
}

/// A server tag in a small capsule.
enum TagChip {
    @discardableResult static func draw(_ s: String, x: CGFloat, midY: CGFloat) -> CGFloat {
        let f = NSFont.systemFont(ofSize: 10, weight: .semibold), w = ceil(s.size(f).width) + 10
        Theme.fill.setFill()
        NSBezierPath(roundedRect: CGRect(x: x, y: midY - 8, width: w, height: 16), xRadius: 5, yRadius: 5).fill()
        s.draw(in: CGRect(x: x, y: midY - 6.5, width: w, height: 13), f, Theme.secondary, align: .center)
        return w
    }
}
