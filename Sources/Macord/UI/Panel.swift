import AppKit

/// A flat, solid surface. Everything that floats or stands apart sits on one of these.
class Panel: NSView {
    var color: NSColor { didSet { needsDisplay = true } }
    var border: NSColor? { didSet { needsDisplay = true } }
    var cornerRadius: CGFloat { didSet { needsDisplay = true } }
    var contentView: NSView? {
        didSet {
            oldValue?.removeFromSuperview()
            guard let v = contentView else { return }
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
            // Not required on two sides, so a panel may start out without a size.
            let end = [trailingAnchor.constraint(equalTo: v.trailingAnchor), bottomAnchor.constraint(equalTo: v.bottomAnchor)]
            end.forEach { $0.priority = .defaultHigh }
            NSLayoutConstraint.activate([v.topAnchor.constraint(equalTo: topAnchor), v.leadingAnchor.constraint(equalTo: leadingAnchor)] + end)
        }
    }

    init(_ color: NSColor = Theme.raised, border: NSColor? = nil, radius: CGFloat = 0) {
        self.color = color
        self.border = border
        cornerRadius = radius
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }
    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer!.backgroundColor = color.cgColor
        layer!.cornerRadius = cornerRadius
        layer!.borderWidth = border == nil ? 0 : 1
        layer!.borderColor = border?.cgColor
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
}

/// The root of a popover. Puts a solid colour behind it, arrow included.
final class Backdrop: NSView {
    private weak var behind: Panel?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, behind == nil, let outer = superview else { return }
        let p = Panel(Theme.raised)
        p.frame = outer.bounds
        p.autoresizingMask = [.width, .height]
        outer.addSubview(p, positioned: .below, relativeTo: self)
        behind = p
    }
}

/// A flat button: a picture, words, or both.
class FlatButton: NSButton {
    enum Look { case plain, filled, tab }
    var look: Look { didSet { needsDisplay = true } }
    /// Stays lit while what it opens is showing.
    var isOn = false { didSet { if oldValue != isOn { needsDisplay = true; setAccessibilityValue(isOn ? 1 : 0) } } }
    var symbol: String? { didSet { if oldValue != symbol { needsDisplay = true; invalidateIntrinsicContentSize() } } }
    /// In a column, where the pictures should line up.
    var leading = false
    /// Without room the words go away, and the tooltip explains.
    var showsTitle = true { didSet { if oldValue != showsTitle { needsDisplay = true; invalidateIntrinsicContentSize() } } }
    var handler: () -> Void
    private var over = false { didSet { if oldValue != over { needsDisplay = true } } }
    private var tracking: NSTrackingArea?

    init(_ title: String, _ symbol: String? = nil, look: Look = .plain, tip: String? = nil, _ handler: @escaping () -> Void) {
        self.handler = handler
        self.symbol = symbol
        self.look = look
        super.init(frame: .zero)
        self.title = title
        toolTip = tip
        isBordered = false
        refusesFirstResponder = true
        font = .systemFont(ofSize: 13, weight: .medium)
        target = self
        action = #selector(fire)
        setAccessibilityLabel(title.isEmpty ? tip : title)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func fire() { handler() }

    private var words: Bool { showsTitle && !title.isEmpty }
    override var title: String { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    override var intrinsicContentSize: NSSize {
        let w = words ? ceil((title as NSString).size(withAttributes: [.font: font!]).width) : 0
        let icon: CGFloat = symbol == nil ? 0 : 20
        let pad: CGFloat = look == .filled ? 28 : look == .tab ? 20 : 14
        return NSSize(width: w + icon + (w > 0 && icon > 0 ? 5 : 0) + pad, height: look == .filled ? controlSize == .large ? 32 : 28 : 28)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if tracking == nil { tracking = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self); addTrackingArea(tracking!) }
    }
    override func mouseEntered(with e: NSEvent) { over = true }
    override func mouseExited(with e: NSEvent) { over = false }

    override func draw(_ d: NSRect) {
        let r = bounds, shape = NSBezierPath(roundedRect: r, xRadius: 8, yRadius: 8)
        var color = Theme.text
        if let c = bezelColor {
            c.setFill()
            shape.fill()
            color = .white
        } else {
            switch look {
            case .filled: Theme.strongFill.setFill(); shape.fill(); color = contentTintColor ?? Theme.text
            case .plain, .tab:
                color = isOn || over ? Theme.text : contentTintColor ?? Theme.secondary
                if isOn { NSColor.secondarySystemFill.setFill(); shape.fill() }
            }
        }
        if isEnabled, over || isHighlighted { (isHighlighted ? Theme.strongFill : Theme.fill).setFill(); shape.fill() }
        if !isEnabled { color = color.withAlphaComponent(0.4) }
        let tw = words ? ceil((title as NSString).size(withAttributes: [.font: font!]).width) : 0
        let icon: CGFloat = symbol == nil ? 0 : 20, gap: CGFloat = tw > 0 && icon > 0 ? 5 : 0
        let room = min(tw, r.width - icon - gap - 8)
        var x = leading ? 10 : r.midX - (icon + gap + room) / 2
        if let symbol { Theme.draw(symbol: symbol, in: CGRect(x: x, y: r.minY, width: icon, height: r.height), size: 13, color: color); x += icon + gap }
        if words {
            let h = ceil(font!.ascender - font!.descender)
            title.draw(in: CGRect(x: x, y: r.midY - h / 2 - 0.5, width: room + 1, height: h + 2), font!, color)
        }
    }
}

/// A row of words of which one is chosen.
final class FlatTabs: NSStackView {
    private(set) var selected = 0
    var changed: () -> Void = {}
    private var buttons: [FlatButton] = []

    init(_ names: [String]) {
        super.init(frame: .zero)
        spacing = 4
        for (i, n) in names.enumerated() {
            let b = FlatButton(n, look: .tab) { [weak self] in self?.select(i); self?.changed() }
            b.setAccessibilityRole(.radioButton)
            buttons.append(b)
            addArrangedSubview(b)
        }
        select(0)
    }
    required init?(coder: NSCoder) { fatalError() }

    func select(_ i: Int) { selected = i; for (k, b) in buttons.enumerated() { b.isOn = k == i } }
    func rename(_ i: Int, _ s: String) { if buttons[i].title != s { buttons[i].title = s; buttons[i].setAccessibilityLabel(s) } }
}

/// A flat search field.
final class SearchField: NSSearchField {
    /// Without its bezel the system's cell sticks everything to the top.
    private final class Cell: NSSearchFieldCell {
        private func middle(_ r: NSRect, _ h: CGFloat) -> NSRect { NSRect(x: r.minX, y: r.minY + ((r.height - h) / 2).rounded(), width: r.width, height: h) }
        override func searchButtonRect(forBounds r: NSRect) -> NSRect { middle(NSRect(x: r.minX + 6, y: r.minY, width: 20, height: r.height), 20) }
        override func cancelButtonRect(forBounds r: NSRect) -> NSRect { middle(NSRect(x: r.maxX - 25, y: r.minY, width: 20, height: r.height), 20) }
        override func searchTextRect(forBounds r: NSRect) -> NSRect { middle(NSRect(x: r.minX + 28, y: r.minY, width: max(0, r.width - 54), height: r.height), 17) }
        override func edit(withFrame r: NSRect, in v: NSView, editor t: NSText, delegate d: Any?, event e: NSEvent?) { super.edit(withFrame: searchTextRect(forBounds: r), in: v, editor: t, delegate: d, event: e) }
        override func select(withFrame r: NSRect, in v: NSView, editor t: NSText, delegate d: Any?, start s: Int, length n: Int) { super.select(withFrame: searchTextRect(forBounds: r), in: v, editor: t, delegate: d, start: s, length: n) }
    }
    override class var cellClass: AnyClass? { get { Cell.self } set {} }

    init(_ placeholder: String = "Search") {
        super.init(frame: .zero)
        placeholderString = placeholder
        isBezeled = false
        isBordered = false
        drawsBackground = false
        focusRingType = .none
        font = .systemFont(ofSize: 13)
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 30) }
    override func draw(_ d: NSRect) {
        Theme.field.setFill()
        let p = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
        p.fill()
        Theme.line.setStroke()
        p.stroke()
        super.draw(d)
    }
}

/// The strip along the top of the window: where you are, and your mentions.
final class TitleStrip: Panel {
    static let height: CGFloat = 32
    private let label = NSTextField(labelWithString: "")
    let inbox: FlatButton

    init(_ open: @escaping () -> Void) {
        inbox = FlatButton("Inbox", "tray.fill", tip: "Messages that mention you (⌘I)", open)
        super.init(Theme.base)
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.textColor = Theme.secondary
        label.alignment = .center
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
        addSubview(inbox)
    }
    required init?(coder: NSCoder) { fatalError() }
    var text: String { get { label.stringValue } set { label.stringValue = newValue } }
    override var mouseDownCanMoveWindow: Bool { true }
    override func layout() {
        super.layout()
        let w = inbox.intrinsicContentSize.width
        inbox.frame = CGRect(x: bounds.width - w - 10, y: (bounds.height - 26) / 2, width: w, height: 26)
        let side = max(90, w + 20)
        label.frame = CGRect(x: side, y: (bounds.height - 17) / 2, width: max(0, bounds.width - side * 2), height: 17)
    }
}

/// The bar above a channel: its name and topic, and buttons that say what they do.
final class HeaderBar: Panel, NSSearchFieldDelegate {
    static let height: CGFloat = 48
    let call, threads, pins, members: FlatButton
    let search = SearchField()
    private let icon = NSImageView()
    private let avatar = AvatarView()
    private let title = NSTextField(labelWithString: "")
    private let topic = NSTextField(labelWithString: "")
    private let rule = Panel(Theme.line), bottom = Panel(Theme.line)
    /// Takes the place of the topic, for pages with their own controls.
    var accessory: NSView? {
        didSet {
            guard oldValue !== accessory else { return }
            oldValue?.removeFromSuperview()
            if let accessory { accessory.translatesAutoresizingMaskIntoConstraints = true; addSubview(accessory) }
            needsLayout = true
        }
    }

    init(_ n: Navigator) {
        call = FlatButton("Call", "phone.fill") { [weak n] in n?.startCall(nil) }
        threads = FlatButton("Threads", "bubble.left.and.bubble.right.fill", tip: "Threads in this channel (⇧⌘T)") { [weak n] in n?.toggle(.threads) }
        pins = FlatButton("Pins", "pin.fill", tip: "Pinned messages (⇧⌘P)") { [weak n] in n?.toggle(.pins) }
        members = FlatButton("Members", "person.2.fill", tip: "Show or hide the member list (⌥⌘M)") { [weak n] in n?.toggleMembers(nil) }
        super.init(Theme.chat)
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        topic.font = .systemFont(ofSize: 13)
        topic.textColor = Theme.secondary
        for l in [title, topic] { l.lineBreakMode = .byTruncatingTail; l.maximumNumberOfLines = 1 }
        icon.contentTintColor = Theme.secondary
        search.target = n
        search.action = #selector(Navigator.searched)
        search.sendsWholeSearchString = true
        search.toolTip = "Search messages (⌘F). Filters: from:name in:channel has:image mentions:name before:2025-01-31 after:2025-01-01"
        for v in [icon, avatar, title, rule, topic, call, threads, pins, members, search, bottom] { addSubview(v) }
    }
    required init?(coder: NSCoder) { fatalError() }
    override var mouseDownCanMoveWindow: Bool { true }

    func show(title t: String, topic s: String, symbol: String?, person c: Channel?) {
        title.stringValue = t
        topic.stringValue = s
        topic.toolTip = s.isEmpty ? nil : s
        icon.image = symbol.map { Theme.symbol($0, 16) }
        icon.isHidden = symbol == nil
        avatar.isHidden = c == nil
        if let c { avatar.show(c) }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let h = bounds.height, buttons = [call, threads, pins, members].filter { !$0.isHidden }
        bottom.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 1)
        icon.frame = CGRect(x: 14, y: (h - 24) / 2, width: 24, height: 24)
        avatar.frame = CGRect(x: 14, y: (h - 24) / 2, width: 24, height: 24)
        let left: CGFloat = 46
        let wanted = ceil(title.intrinsicContentSize.width) + 6
        // First the words on the buttons go, then the search field narrows, then the topic disappears.
        let extra = accessory.map { ceil($0.fittingSize.width) + 30 } ?? 0
        var searching: CGFloat = search.isHidden ? 0 : min(230, max(130, bounds.width * 0.24))
        buttons.forEach { $0.showsTitle = true }
        func width() -> CGFloat { buttons.reduce(0) { $0 + $1.intrinsicContentSize.width + 4 } }
        if left + min(wanted, 260) + extra + width() + searching + 30 > bounds.width { buttons.forEach { $0.showsTitle = false } }
        if left + min(wanted, 160) + extra + width() + searching + 30 > bounds.width { searching = min(searching, 110) }
        var x = bounds.width - 12
        if searching > 0 { x -= searching; search.frame = CGRect(x: x, y: (h - 30) / 2, width: searching, height: 30); x -= 8 }
        for b in buttons.reversed() { let w = b.intrinsicContentSize.width; x -= w; b.frame = CGRect(x: x, y: (h - 28) / 2, width: w, height: 28); x -= 4 }
        let room = max(0, x - left - 8)
        let tw = min(wanted, max(0, room - extra))
        title.frame = CGRect(x: left, y: (h - 19) / 2, width: tw, height: 19)
        let after = left + tw + 12, rest = x - after - 14
        rule.isHidden = accessory == nil && (topic.stringValue.isEmpty || rest < 60)
        rule.frame = CGRect(x: after, y: (h - 22) / 2, width: 1, height: 22)
        topic.isHidden = accessory != nil || rule.isHidden
        topic.frame = CGRect(x: after + 12, y: (h - 17) / 2, width: max(0, rest), height: 17)
        if let accessory { let s = accessory.fittingSize; accessory.frame = CGRect(x: after + 12, y: (h - s.height) / 2, width: s.width, height: s.height) }
        for b in [call, threads, pins, members] where b.toolTip == nil { b.toolTip = b.title }
    }
}
