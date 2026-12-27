import AppKit

protocol MessageListDelegate: AnyObject {
    func list(_ list: MessageList, hit: Hit, in m: Message, view: NSView, rect: CGRect)
    func list(_ list: MessageList, text action: TextAction, in m: Message, view: NSView, rect: CGRect)
    func list(_ list: MessageList, menuFor m: Message, hit: Hit?, text: TextAction?, selection: String) -> NSMenu
    func listNeedsOlder(_ list: MessageList)
    func listNeedsNewer(_ list: MessageList)
    func listScrolled(_ list: MessageList)
    func hoverActions(for m: Message) -> [(symbol: String, tip: String, run: (NSView) -> Void)]
}

/// The text part of a row. Rows with pictures get one of these above and below each picture, so the
/// picture's area never costs a second bitmap.
private final class CanvasLayer: CALayer {
    weak var row: RowView?
    var offset: CGFloat = 0

    override init() {
        super.init()
        contentsFormat = .RGBA8Uint
        needsDisplayOnBoundsChange = true
        actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "onOrderIn": NSNull(), "onOrderOut": NSNull(), "sublayers": NSNull()]
    }
    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(in c: CGContext) {
        guard let row, let l = row.layout else { return }
        c.saveGState()
        if !contentsAreFlipped() { c.translateBy(x: 0, y: bounds.height); c.scaleBy(x: 1, y: -1) }
        c.translateBy(x: 0, y: -offset)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
        let band = CGRect(x: 0, y: offset, width: bounds.width, height: bounds.height)
        Twemoji.target = self
        row.effectiveAppearance.performAsCurrentDrawingAppearance { l.draw(band, c, row.selection) }
        Twemoji.target = nil
        NSGraphicsContext.restoreGraphicsState()
        c.restoreGState()
    }
}

extension RowLayout {
    func draw(_ band: CGRect, _ c: CGContext, _ selection: [Int: NSRange]) {
        for s in shapes where s.rect.intersects(band) {
            let r = min(s.radius, min(s.rect.width, s.rect.height) / 2)
            let path = NSBezierPath(roundedRect: s.stroke == nil ? s.rect : s.rect.insetBy(dx: 0.5, dy: 0.5), xRadius: r, yRadius: r)
            if let f = s.fill { f.setFill(); path.fill() }
            if let k = s.stroke { k.setStroke(); path.stroke() }
        }
        for t in labels where t.rect.intersects(band) { t.text.draw(in: t.rect, t.font, t.color, align: t.align) }
        for s in symbols where s.rect.intersects(band) { Theme.draw(symbol: s.name, in: s.rect, size: s.size, color: s.color) }
        for (i, t) in texts.enumerated() where CGRect(origin: t.origin, size: t.block.size).intersects(band) { t.block.draw(at: t.origin, in: c, selection: selection[i]) }
    }
}

/// Small shared overlays for videos and covered pictures.
private enum Badge {
    static let play = make(CGSize(width: 48, height: 48)) { r in
        NSColor.black.withAlphaComponent(0.55).setFill()
        NSBezierPath(ovalIn: r.insetBy(dx: 1, dy: 1)).fill()
        Theme.draw(symbol: "play.fill", in: r.offsetBy(dx: 1.5, dy: 0), size: 18, color: .white)
    }
    static let spoiler = make(CGSize(width: 84, height: 28)) { r in
        NSColor.black.withAlphaComponent(0.6).setFill()
        NSBezierPath(roundedRect: r, xRadius: 14, yRadius: 14).fill()
        "Spoiler".draw(in: r.offsetBy(dx: 0, dy: 5), .systemFont(ofSize: 13, weight: .semibold), .white, align: .center)
    }
    private static func make(_ s: CGSize, _ draw: @escaping (CGRect) -> Void) -> CGImage? {
        guard let c = CGContext(data: nil, width: Int(s.width * 2), height: Int(s.height * 2), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        c.translateBy(x: 0, y: s.height * 2)
        c.scaleBy(x: 2, y: -2)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
        draw(CGRect(origin: .zero, size: s))
        NSGraphicsContext.restoreGraphicsState()
        return c.makeImage()
    }
}

final class RowView: NSView {
    fileprivate(set) var layout: RowLayout?
    fileprivate(set) var message: Message?
    fileprivate(set) var selection: [Int: NSRange] = [:]
    private let background = CALayer()
    private var canvases: [CanvasLayer] = []
    private var pictures: [ImageLayer] = []
    private var badges: [CALayer] = []
    private var motions: [MotionLayer] = []
    private var audio: [AudioView] = []
    fileprivate var flash = false { didSet { tint() } }
    fileprivate var hovering = false { didSet { if oldValue != hovering { tint() } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        background.actions = ["backgroundColor": NSNull(), "position": NSNull(), "bounds": NSNull()]
        background.cornerRadius = 8
        background.cornerCurve = .continuous
        layer!.addSublayer(background)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); redraw() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); let s = window?.backingScaleFactor ?? 2; canvases.forEach { $0.contentsScale = s; $0.setNeedsDisplay() } }

    fileprivate func redraw() { tint(); canvases.forEach { $0.setNeedsDisplay() } }

    private func tint() {
        guard let layout else { return }
        background.frame = CGRect(x: 6, y: layout.top + 1, width: bounds.width - 12, height: bounds.height - layout.top - 1)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            background.backgroundColor = flash ? NSColor.controlAccentColor.withAlphaComponent(0.22).cgColor : layout.highlight ? Theme.mention.withAlphaComponent(hovering ? 0.16 : 0.1).cgColor : hovering ? Theme.hover.cgColor : nil
        }
    }

    fileprivate func show(_ l: RowLayout, _ m: Message, _ sel: [Int: NSRange]) {
        selection = sel
        if l === layout { redraw(); return }
        layout = l
        message = m
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let scale = window?.backingScaleFactor ?? 2

        // Text bands around the big pictures.
        var bands: [(CGFloat, CGFloat)] = []
        var y: CGFloat = 0
        for p in l.pictures.filter({ $0.rect.height > 90 && $0.rect.minX <= RowBuilder.gutter + 1 }).sorted(by: { $0.rect.minY < $1.rect.minY }) {
            if p.rect.minY > y { bands.append((y, p.rect.minY)) }
            y = max(y, p.rect.maxY)
        }
        if l.height - y > 3 || bands.isEmpty { bands.append((y, l.height)) }
        while canvases.count < bands.count { let c = CanvasLayer(); c.row = self; layer!.insertSublayer(c, above: background); canvases.append(c) }
        while canvases.count > bands.count { canvases.removeLast().removeFromSuperlayer() }
        for (c, b) in zip(canvases, bands) {
            c.contentsScale = scale
            c.offset = b.0
            c.frame = CGRect(x: 0, y: b.0, width: bounds.width, height: b.1 - b.0)
            c.setNeedsDisplay()
        }

        // Pictures, avatars and custom emoji.
        var wanted = l.pictures
        for t in l.texts { for e in t.block.emoji {
            let big = e.box.size > 40
            guard let u = e.box.emoji.picture(pixels: big ? 96 : 48) else { continue }
            wanted.append(.init(url: u, rect: e.rect.offsetBy(dx: t.origin.x, dy: t.origin.y), radius: 0, pixels: big ? 96 : 48, animated: e.box.emoji.animated, fill: false))
        } }
        while pictures.count > wanted.count { pictures.removeLast().removeFromSuperlayer() }
        while pictures.count < wanted.count { let p = ImageLayer(); layer!.addSublayer(p); pictures.append(p) }
        badges.forEach { $0.removeFromSuperlayer() }
        badges = []
        motions.forEach { $0.stop(); $0.removeFromSuperlayer() }
        motions = []
        for (p, w) in zip(pictures, wanted) {
            p.frame = w.rect
            p.cornerRadius = w.radius
            p.contentsGravity = w.fill ? .resizeAspectFill : .resizeAspect
            p.show(w.covered ? nil : w.url, pixels: w.pixels, animated: w.animated)
            if w.covered || w.motion == "" { badge(w.covered ? Badge.spoiler : Badge.play, w.rect) }
            if let u = w.motion, !u.isEmpty { let m = MotionLayer(u); m.frame = w.rect; m.cornerRadius = w.radius; layer!.addSublayer(m); motions.append(m) }
        }
        audio.forEach { $0.removeFromSuperview() }
        audio = l.audio.map { let v = AudioView($0.attachment); v.frame = $0.rect; addSubview(v); return v }
        tint()
        CATransaction.commit()
        setAccessibilityLabel("\(m.author.name), \(Theme.stamp(m.date)): \(l.texts.map(\.block.string.string).joined(separator: " "))")
    }

    private func badge(_ i: CGImage?, _ r: CGRect) {
        guard let i else { return }
        let b = CALayer()
        b.contents = i
        let s = CGSize(width: CGFloat(i.width) / 2, height: CGFloat(i.height) / 2)
        b.frame = CGRect(x: r.midX - s.width / 2, y: r.midY - s.height / 2, width: s.width, height: s.height)
        layer!.addSublayer(b)
        badges.append(b)
    }

    fileprivate func recycle() {
        layout = nil; message = nil; selection = [:]; hovering = false; flash = false
        pictures.forEach { $0.clear() }
        motions.forEach { $0.stop(); $0.removeFromSuperlayer() }
        motions = []
        audio.forEach { $0.removeFromSuperview() }
        audio = []
        canvases.forEach { $0.contents = nil }
    }
}

/// A recycling, bottom-anchored list of messages.
final class MessageList: NSView {
    private struct Row { var message: Message; var layout: RowLayout?; var height: CGFloat; var y: CGFloat = 0; var previous: Snowflake; var isNew: Bool }
    private struct Position: Equatable { var row: Snowflake; var text: Int; var index: Int }

    weak var delegate: MessageListDelegate?
    let scroll = NSScrollView()
    private let document = FlippedView()
    private var rows: [Row] = []
    private var visible: [Snowflake: RowView] = [:]
    private var spare: [RowView] = []
    private var dirty: Set<Snowflake> = []
    private var revealed: [Snowflake: Set<Int>] = [:]
    private var guild: Guild?
    private var layoutWidth: CGFloat = 0
    private var stick = true
    private var anchor: Position?
    private var focus: Position?
    private var hover: Snowflake = 0
    private let hoverBar = NSGlassEffectView()
    private let hoverStack = NSStackView()
    private var quiet = false
    /// Each message stands alone and a click goes to it. For search results, pins and the inbox.
    var isResults = false
    var onOpen: ((Message) -> Void)?
    var topInset: CGFloat = 0 { didSet { insets() } }
    var bottomInset: CGFloat = 0 { didSet { if oldValue != bottomInset { insets() } } }
    /// Shown when a channel has no more history.
    var header: NSView? { didSet { oldValue?.removeFromSuperview(); if let header { document.addSubview(header) }; place() } }

    final class FlippedView: NSView { override var isFlipped: Bool { true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.verticalScrollElasticity = .allowed
        scroll.contentView.postsBoundsChangedNotifications = true
        scroll.documentView = document
        scroll.autoresizingMask = [.width, .height]
        scroll.frame = bounds
        addSubview(scroll)
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        hoverStack.spacing = 0
        hoverStack.edgeInsets = NSEdgeInsets(top: 0, left: 5, bottom: 0, right: 5)
        hoverBar.contentView = hoverStack
        hoverBar.cornerRadius = 15
        hoverBar.isHidden = true
        document.addSubview(hoverBar)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        setAccessibilityRole(.list)
        setAccessibilityLabel("Messages")
    }
    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }

    private func insets() {
        let atBottom = stick
        scroll.contentInsets = NSEdgeInsets(top: topInset, left: 0, bottom: bottomInset, right: 0)
        scroll.scrollerInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        place()
        if atBottom { scrollToBottom() }
    }

    override func layout() {
        super.layout()
        if abs(bounds.width - layoutWidth) > 0.5, bounds.width > 100 {
            layoutWidth = bounds.width
            let keep = topRow()
            for i in rows.indices { rows[i].layout = nil; rows[i].height = 0 }
            measure()
            restore(keep)
        } else { place(); if stick { scrollToBottom() } }
    }

    // MARK: Content

    /// Replaces the content. `reset` forgets the scroll position, for switching channels.
    func show(_ messages: [Message], guild: Guild?, newAfter: Snowflake, reset: Bool) {
        self.guild = guild
        if reset { rows = []; anchor = nil; focus = nil; stick = true; revealed = [:]; for v in visible.values { retire(v) }; visible = [:]; hideHover() }
        let keep = topRow()
        var old: [Snowflake: Row] = [:]
        for r in rows { old[r.message.id] = r }
        var out: [Row] = []
        out.reserveCapacity(messages.count)
        var previous: Message?
        var marked = false
        for m in messages where !(Store.shared.isBlocked(m.author.id) && !m.isSystem) {
            let isNew = !isResults && !marked && newAfter != 0 && m.id > newAfter && m.author.id != Store.shared.me.id && previous != nil
            if isNew { marked = true }
            if let o = old[m.id], o.message === m, o.previous == previous?.id ?? 0, o.isNew == isNew, !dirty.contains(m.id) { out.append(o) } else {
                out.append(Row(message: m, layout: nil, height: 0, previous: previous?.id ?? 0, isNew: isNew))
            }
            previous = m
        }
        rows = out
        dirty = []
        measure()
        if stick { place(); scrollToBottom() } else { restore(keep) }
    }

    func refresh(_ id: Snowflake) { dirty.insert(id) }

    /// Names or colours changed: measure everything again.
    func invalidate() { dirty.formUnion(rows.map(\.message.id)) }

    private func measure() {
        guard layoutWidth > 0 else { return }
        for i in rows.indices where rows[i].height == 0 { build(i) }
    }

    @discardableResult private func build(_ i: Int) -> RowLayout {
        var b = RowBuilder(store: .shared, width: layoutWidth, dark: isDark, guild: guild, revealed: revealed)
        let l = b.build(rows[i].message, previous: i > 0 ? rows[i - 1].message : nil, isFirstNew: rows[i].isNew, standalone: isResults)
        rows[i].layout = l
        rows[i].height = l.height
        return l
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        for i in rows.indices { rows[i].layout = nil }
        tile()
    }

    private func place() {
        let headerHeight = header?.frame.height ?? 0
        var total = headerHeight
        for r in rows { total += r.height }
        let view = scroll.contentView.bounds.height - topInset - bottomInset
        let height = max(total + 10, view)
        var y = isResults ? 0 : height - total - 10
        header?.frame = CGRect(x: 0, y: y, width: layoutWidth, height: headerHeight)
        y += headerHeight
        for i in rows.indices { rows[i].y = y; y += rows[i].height }
        quiet = true
        document.setFrameSize(CGSize(width: layoutWidth, height: height))
        quiet = false
        tile()
    }

    private func topRow() -> (Snowflake, CGFloat)? {
        let top = scroll.contentView.bounds.minY + topInset
        guard let r = rows.first(where: { $0.y + $0.height > top }) else { return nil }
        return (r.message.id, r.y - top)
    }

    private func restore(_ keep: (Snowflake, CGFloat)?) {
        place()
        if stick { scrollToBottom(); return }
        guard let keep, let r = rows.first(where: { $0.message.id >= keep.0 }) else { return }
        scroll(to: r.y - keep.1 - topInset)
    }

    private func scroll(to y: CGFloat) {
        let limit = document.frame.height - scroll.contentView.bounds.height + bottomInset
        scroll.contentView.setBoundsOrigin(CGPoint(x: 0, y: max(-topInset, min(y, limit))))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    var isAtBottom: Bool { stick }

    func scrollToBottom() { stick = true; scroll(to: .greatestFiniteMagnitude) }

    func scroll(to id: Snowflake, highlight: Bool = true) {
        guard let i = rows.firstIndex(where: { $0.message.id == id }) else { return }
        stick = false
        scroll(to: rows[i].y - scroll.contentView.bounds.height / 3)
        tile()
        guard highlight, let v = visible[id] else { return }
        v.flash = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak v] in v?.flash = false }
    }

    func scrollToFirstNew() -> Bool {
        guard let r = rows.first(where: \.isNew) else { return false }
        guard r.y < scroll.contentView.bounds.minY + topInset else { return true }
        stick = false
        scroll(to: r.y - topInset - 40)
        return true
    }

    private var seen = CGSize.zero
    @objc private func scrolled() {
        guard !quiet else { return }
        let b = scroll.contentView.bounds
        // Being resized isn't scrolling: whoever was at the bottom stays there.
        guard b.size == seen else { seen = b.size; if stick { needsLayout = true }; tile(); return }
        stick = b.maxY >= document.frame.height + bottomInset - 24
        tile()
        guard !rows.isEmpty else { return }
        if b.minY < 600 { delegate?.listNeedsOlder(self) }
        if b.maxY > document.frame.height - 400 { delegate?.listNeedsNewer(self) }
        delegate?.listScrolled(self)
    }

    /// Puts views where they're needed and takes back the ones that scrolled away.
    private func tile() {
        guard layoutWidth > 0 else { return }
        let b = scroll.contentView.bounds.insetBy(dx: 0, dy: -120)
        var live = Set<Snowflake>()
        let first = firstRow(from: b.minY)
        var i = first
        while i < rows.count, rows[i].y < b.maxY { live.insert(rows[i].message.id); i += 1 }
        for (id, v) in visible where !live.contains(id) { retire(v); visible[id] = nil }
        i = first
        while i < rows.count, rows[i].y < b.maxY {
            let r = rows[i]
            let l = r.layout ?? build(i)
            let v: RowView
            if let known = visible[r.message.id] { v = known } else {
                v = spare.popLast() ?? RowView(frame: .zero)
                visible[r.message.id] = v
                if v.superview == nil { document.addSubview(v, positioned: .below, relativeTo: hoverBar) }
                v.isHidden = false
            }
            let f = CGRect(x: 0, y: r.y, width: layoutWidth, height: r.height)
            if v.frame != f { v.frame = f }
            if v.layout !== l { v.show(l, r.message, selection(in: i)) }
            i += 1
        }
        // Heights are enough for rows far away; their layouts can be rebuilt.
        for k in rows.indices where rows[k].layout != nil && (rows[k].y > b.maxY + 1500 || rows[k].y + rows[k].height < b.minY - 1500) { rows[k].layout = nil }
        if spare.count > 6 { for v in spare[6...] { v.removeFromSuperview() }; spare.removeLast(spare.count - 6) }
    }

    private func firstRow(from y: CGFloat) -> Int {
        var lo = 0, hi = rows.count
        while lo < hi { let m = (lo + hi) / 2; if rows[m].y + rows[m].height < y { lo = m + 1 } else { hi = m } }
        return lo
    }

    private func retire(_ v: RowView) { v.recycle(); v.isHidden = true; spare.append(v) }

    // MARK: Mouse

    private func locate(_ e: NSEvent) -> (index: Int, view: RowView, point: CGPoint)? {
        let p = document.convert(e.locationInWindow, from: nil)
        let i = firstRow(from: p.y)
        guard i < rows.count, let v = visible[rows[i].message.id], v.frame.contains(p) else { return nil }
        return (i, v, CGPoint(x: p.x, y: p.y - rows[i].y))
    }

    private func textHit(_ l: RowLayout, _ p: CGPoint) -> (TextAction, CGRect)? {
        for t in l.texts {
            let q = CGPoint(x: p.x - t.origin.x, y: p.y - t.origin.y)
            if let (a, r) = t.block.action(at: q) { return (a, (t.block.rects(r).first ?? .zero).offsetBy(dx: t.origin.x, dy: t.origin.y)) }
        }
        return nil
    }

    override func mouseMoved(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        guard p.y > topInset, p.y < bounds.height - bottomInset + 8, let (i, v, q) = locate(e), let l = v.layout else { hideHover(); NSCursor.arrow.set(); return }
        if hover != rows[i].message.id {
            visible[hover]?.hovering = false
            hover = rows[i].message.id
            v.hovering = true
            showHover(rows[i].message, v)
        }
        if !hoverBar.isHidden, hoverBar.frame.contains(document.convert(e.locationInWindow, from: nil)) { NSCursor.arrow.set(); toolTip = nil; return }
        if let (a, _) = textHit(l, q) { NSCursor.pointingHand.set(); toolTip = a.tooltip } else if let t = l.targets.last(where: { $0.rect.contains(q) }) { NSCursor.pointingHand.set(); toolTip = t.tip } else {
            let overText = l.texts.contains { $0.selectable && CGRect(origin: $0.origin, size: $0.block.size).contains(q) }
            (overText ? NSCursor.iBeam : .arrow).set()
            toolTip = l.compact && q.x < RowBuilder.gutter ? l.hoverTime.map(Theme.stamp) : nil
        }
    }

    override func mouseExited(with e: NSEvent) { hideHover() }

    private func hideHover() {
        visible[hover]?.hovering = false
        hover = 0
        hoverBar.isHidden = true
    }

    private func showHover(_ m: Message, _ v: RowView) {
        guard m.delivery == .sent, let actions = delegate?.hoverActions(for: m), !actions.isEmpty else { hoverBar.isHidden = true; return }
        hoverStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for a in actions {
            let b = IconButton(a.symbol, a.tip, size: 13) { [weak self] in guard let self else { return }; a.run(self.hoverBar) }
            b.widthAnchor.constraint(equalToConstant: 30).isActive = true
            b.heightAnchor.constraint(equalToConstant: 30).isActive = true
            hoverStack.addArrangedSubview(b)
        }
        let w = CGFloat(actions.count) * 30 + 10
        hoverBar.frame = CGRect(x: layoutWidth - w - 22, y: v.frame.minY + (v.layout?.top ?? 0) - 14, width: w, height: 30)
        hoverBar.isHidden = false
    }

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        guard let (i, v, p) = locate(e), let l = v.layout else { select(nil, nil); return }
        let m = rows[i].message
        let start = position(i, l, p)
        if e.clickCount == 2, let start, let t = l.texts[safe: start.text] {
            let r = t.block.string.doubleClick(at: min(start.index, max(0, t.block.string.length - 1)))
            select(Position(row: m.id, text: start.text, index: r.location), Position(row: m.id, text: start.text, index: NSMaxRange(r)))
            return
        }
        if e.clickCount == 3, let start, let t = l.texts[safe: start.text] {
            select(Position(row: m.id, text: start.text, index: 0), Position(row: m.id, text: start.text, index: t.block.string.length))
            return
        }
        select(nil, nil)

        // Dragging selects; letting go without moving clicks.
        var dragged = false
        window?.trackEvents(matching: [.leftMouseDragged, .leftMouseUp], timeout: .infinity, mode: .eventTracking) { [weak self] event, stop in
            guard let self, let event else { stop.pointee = true; return }
            if event.type == .leftMouseUp { stop.pointee = true; return }
            let d = hypot(event.locationInWindow.x - e.locationInWindow.x, event.locationInWindow.y - e.locationInWindow.y)
            guard dragged || d > 3 else { return }
            dragged = true
            self.document.autoscroll(with: event)
            if let start, let (k, w, q) = self.locate(event), let wl = w.layout, let end = self.position(k, wl, q) { self.select(start, end) }
        }
        guard !dragged else { return }
        if let (a, r) = textHit(l, p) {
            if case .spoiler(let n) = a.kind {
                let key = l.texts.first { $0.block.string.length > 0 && CGRect(origin: $0.origin, size: $0.block.size).contains(p) }?.revealKey ?? m.id
                reveal(key == 0 ? m.id : key, n, row: m.id)
            } else { delegate?.list(self, text: a, in: m, view: v, rect: r) }
        } else if isResults { onOpen?(m) } else if let t = l.targets.last(where: { $0.rect.contains(p) }) {
            if case .reveal = t.hit { for k in m.attachments.indices { revealed[m.id, default: []].insert(-1 - k) }; remeasure(m.id) } else { delegate?.list(self, hit: t.hit, in: m, view: v, rect: t.rect) }
        }
    }

    private func reveal(_ key: Snowflake, _ n: Int, row: Snowflake) { revealed[key, default: []].insert(n); remeasure(row) }

    private func remeasure(_ id: Snowflake) {
        guard let i = rows.firstIndex(where: { $0.message.id == id }) else { return }
        let keep = topRow()
        build(i)
        restore(keep)
    }

    override func menu(for e: NSEvent) -> NSMenu? {
        guard let (i, v, p) = locate(e), let l = v.layout else { return nil }
        return delegate?.list(self, menuFor: rows[i].message, hit: l.targets.last { $0.rect.contains(p) }?.hit, text: textHit(l, p)?.0, selection: selectedText)
    }

    // MARK: Selection

    private func position(_ i: Int, _ l: RowLayout, _ p: CGPoint) -> Position? {
        let texts = l.texts.enumerated().filter { $0.element.selectable }
        guard let best = texts.min(by: { distance($0.element, p) < distance($1.element, p) }) else { return nil }
        let t = best.element
        return Position(row: rows[i].message.id, text: best.offset, index: t.block.index(at: CGPoint(x: p.x - t.origin.x, y: p.y - t.origin.y)))
    }

    private func distance(_ t: RowLayout.Text, _ p: CGPoint) -> CGFloat {
        let r = CGRect(origin: t.origin, size: t.block.size)
        return max(0, r.minY - p.y, p.y - r.maxY) * 100 + max(0, r.minX - p.x, p.x - r.maxX)
    }

    private func select(_ a: Position?, _ b: Position?) {
        guard anchor != a || focus != b else { return }
        anchor = a
        focus = b
        for (i, r) in rows.enumerated() { if let v = visible[r.message.id], let l = v.layout { let s = selection(in: i); if s != v.selection { v.show(l, r.message, s) } } }
    }

    private func ordered() -> (Position, Position, Int, Int)? {
        guard let a = anchor, let f = focus, let i = rows.firstIndex(where: { $0.message.id == a.row }), let k = rows.firstIndex(where: { $0.message.id == f.row }) else { return nil }
        return (i, a.text, a.index) <= (k, f.text, f.index) ? (a, f, i, k) : (f, a, k, i)
    }

    private func selection(in i: Int) -> [Int: NSRange] {
        guard let (a, b, from, to) = ordered(), i >= from, i <= to else { return [:] }
        let l = rows[i].layout ?? build(i)
        var out: [Int: NSRange] = [:]
        for (n, t) in l.texts.enumerated() where t.selectable {
            if i == from && n < a.text || i == to && n > b.text { continue }
            let s = i == from && n == a.text ? a.index : 0
            let e = i == to && n == b.text ? b.index : t.block.string.length
            if e > s { out[n] = NSRange(location: s, length: e - s) }
        }
        return out
    }

    var selectedText: String {
        guard let (_, _, from, to) = ordered() else { return "" }
        var out: [String] = []
        for i in from...to {
            let l = rows[i].layout ?? build(i)
            let s = selection(in: i).sorted { $0.key < $1.key }.map { l.texts[$0.key].block.text($0.value) }.joined(separator: "\n")
            guard !s.isEmpty else { continue }
            out.append(from == to ? s : "\(rows[i].message.author.name): \(s)")
        }
        return out.joined(separator: "\n")
    }

    @objc func copy(_ sender: Any?) {
        let s = selectedText
        guard !s.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }

    override func selectAll(_ sender: Any?) {
        guard let f = rows.first, let l = rows.indices.last else { return }
        let last = rows[l].layout ?? build(l)
        let n = last.texts.indices.last ?? 0
        select(Position(row: f.message.id, text: 0, index: 0), Position(row: rows[l].message.id, text: n, index: last.texts[safe: n]?.block.string.length ?? 0))
    }

    /// Typing anywhere in the list goes to the composer.
    var onType: ((NSEvent) -> Void)?
    override func keyDown(with e: NSEvent) {
        switch e.specialKey {
        case .pageUp: scroll(to: scroll.contentView.bounds.minY - scroll.contentView.bounds.height * 0.8)
        case .pageDown: scroll(to: scroll.contentView.bounds.minY + scroll.contentView.bounds.height * 0.8)
        case .home: scroll(to: -10_000)
        case .end: scrollToBottom()
        case .upArrow: scroll(to: scroll.contentView.bounds.minY - 60)
        case .downArrow: scroll(to: scroll.contentView.bounds.minY + 60)
        default: onType?(e)
        }
    }

    /// Drops recycled views and off-screen layouts.
    func releaseMemory() {
        spare.forEach { $0.removeFromSuperview() }
        spare = []
        for i in rows.indices where visible[rows[i].message.id] == nil { rows[i].layout = nil }
    }
}

extension Array { subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil } }
