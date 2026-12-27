import AppKit

/// Emoji, GIFs and stickers in one popover. Built when opened, gone when closed.
final class Picker: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSPopoverDelegate {
    enum Tab: Int { case emoji, gifs, stickers }
    enum Pick { case emoji(Emoji), gif(String), sticker(Sticker) }
    struct GIF { var url: String; var preview: String; var video: String; var width: Int; var height: Int }

    enum Row { case header(String), emoji([(Emoji, String)]), stickers([Sticker]), gifs([GIF]), categories([(String, String)]) }

    private(set) static weak var current: NSPopover?

    static func show(_ tab: Tab, for c: Channel, from v: NSView, rect: CGRect? = nil, only: Bool = false, _ then: @escaping (Pick) -> Void) {
        current?.close()
        let p = NSPopover()
        let k = Picker(tab, c, only, p, then)
        p.contentViewController = k
        p.behavior = .transient
        p.delegate = k
        p.show(relativeTo: rect ?? v.bounds, of: v, preferredEdge: .minY)
        current = p
    }

    /// Emoji the user may use here, by server. Without Nitro that's only this server's still ones, as in the official app.
    static func customEmoji(for c: Channel) -> [(Guild, [Emoji])] {
        let s = Store.shared
        let mine = { (g: Guild) in g.members[s.me.id]?.roles ?? [] }
        func usable(_ g: Guild) -> [Emoji] { let r = mine(g); return g.emojis.filter { e in e.available && (s.premium > 0 || !e.animated) && (e.roles.isEmpty || e.roles.contains(where: r.contains)) } }
        var out: [(Guild, [Emoji])] = []
        if let g = s.guilds[c.guildID] { let l = usable(g); if !l.isEmpty { out.append((g, l)) } }
        if s.premium > 0, s.can(Permission.externalEmoji, in: c) || c.guildID == 0 {
            for id in s.folders.flatMap(\.guilds) where id != c.guildID { if let g = s.guilds[id] { let l = usable(g); if !l.isEmpty { out.append((g, l)) } } }
        }
        return out
    }

    static var recent: [String] {
        get { UserDefaults.standard.stringArray(forKey: "recentEmoji") ?? ["👍", "❤️", "😂", "🎉", "😮", "😢", "🔥", "👀"] }
        set { UserDefaults.standard.set(Array(newValue.prefix(18)), forKey: "recentEmoji") }
    }
    static func remember(_ e: Emoji) { recent = [e.markup] + recent.filter { $0 != e.markup } }
    static func parse(_ s: String) -> Emoji? {
        guard s.hasPrefix("<") else { return Emoji(id: 0, name: s) }
        let p = s.dropFirst().dropLast().split(separator: ":", omittingEmptySubsequences: false)
        guard p.count == 3, let id = UInt64(p[2]) else { return nil }
        return Emoji(id: id, name: String(p[1]), animated: p[0] == "a")
    }

    private var tab: Tab
    private let channel: Channel
    private let only: Bool
    private unowned let popover: NSPopover
    private let then: (Pick) -> Void
    private let search = NSSearchField()
    private let tabs = NSSegmentedControl(labels: ["Emoji", "GIFs", "Stickers"], trackingMode: .selectOne, target: nil, action: nil)
    private let table = NSTableView()
    private let hint = NSTextField(labelWithString: "")
    private var rows: [Row] = []
    private var standard: [(name: String, symbol: String, items: [EmojiCatalog.Item])] = []
    private var jump = NSStackView()
    private var request = 0

    private init(_ t: Tab, _ c: Channel, _ only: Bool, _ p: NSPopover, _ then: @escaping (Pick) -> Void) {
        tab = t; channel = c; self.only = only; popover = p; self.then = then
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let v = NSView(frame: CGRect(x: 0, y: 0, width: 408, height: 440))
        search.sendsSearchStringImmediately = false
        search.delegate = self
        tabs.selectedSegment = tab.rawValue
        tabs.target = self
        tabs.action = #selector(switched)
        tabs.isHidden = only
        table.addTableColumn(NSTableColumn(identifier: .init("c")))
        table.headerView = nil
        table.backgroundColor = .clear
        table.style = .plain
        table.intercellSpacing = .zero
        table.selectionHighlightStyle = .none
        table.dataSource = self
        table.delegate = self
        table.refusesFirstResponder = true
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        hint.font = Theme.font(-2)
        hint.textColor = Theme.secondary
        hint.lineBreakMode = .byTruncatingTail
        jump.spacing = 0
        jump.distribution = .fillEqually
        for x in [tabs, search, scroll, hint, jump] { x.translatesAutoresizingMaskIntoConstraints = false; v.addSubview(x) }
        NSLayoutConstraint.activate([
            tabs.topAnchor.constraint(equalTo: v.topAnchor, constant: 12), tabs.centerXAnchor.constraint(equalTo: v.centerXAnchor),
            search.topAnchor.constraint(equalTo: only ? v.topAnchor : tabs.bottomAnchor, constant: only ? 12 : 8),
            search.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 12), search.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -12),
            scroll.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 8), scroll.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 12), scroll.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -4),
            scroll.bottomAnchor.constraint(equalTo: hint.topAnchor, constant: -4),
            hint.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 14), hint.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -10), hint.heightAnchor.constraint(equalToConstant: 16), hint.widthAnchor.constraint(equalToConstant: 140),
            jump.leadingAnchor.constraint(equalTo: hint.trailingAnchor), jump.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -10), jump.centerYAnchor.constraint(equalTo: hint.centerYAnchor), jump.heightAnchor.constraint(equalToConstant: 22),
        ])
        view = v
        preferredContentSize = v.frame.size
        reload()
    }

    override func viewDidAppear() { view.window?.makeFirstResponder(search) }
    func popoverDidClose(_ n: Notification) { rows = []; standard = []; table.reloadData(); Memory.trim() }

    @objc private func switched() { tab = Tab(rawValue: tabs.selectedSegment)!; search.stringValue = ""; reload(); view.window?.makeFirstResponder(search) }
    func controlTextDidChange(_ n: Notification) { if tab == .gifs { request += 1; let r = request; DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in if self?.request == r { self?.reload() } } } else { reload() } }

    func control(_ c: NSControl, textView: NSTextView, doCommandBy s: Selector) -> Bool {
        guard s == #selector(insertNewline(_:)) else { return false }
        for r in rows { if case .emoji(let l) = r, let f = l.first { choose(.emoji(f.0)); return true } }
        return false
    }

    private func reload() {
        let q = search.stringValue.trimmingCharacters(in: .whitespaces).lowercased()
        search.placeholderString = ["Search emoji", "Search GIFs", "Search stickers"][tab.rawValue]
        hint.stringValue = tab == .gifs ? "" : " "
        rows = []
        jump.arrangedSubviews.forEach { $0.removeFromSuperview() }
        switch tab {
        case .emoji: emoji(q)
        case .stickers: stickers(q)
        case .gifs: gifs(q)
        }
        table.reloadData()
    }

    private func addEmoji(_ title: String, _ items: [(Emoji, String)], symbol: String? = nil) {
        guard !items.isEmpty else { return }
        if let symbol {
            let at = rows.count
            jump.addArrangedSubview(IconButton(symbol, title, size: 12) { [weak self] in guard let self else { return }; self.table.scroll(CGPoint(x: 0, y: self.table.rect(ofRow: at).minY)) })
        }
        rows.append(.header(title))
        for i in stride(from: 0, to: items.count, by: 9) { rows.append(.emoji(Array(items[i..<min(i + 9, items.count)]))) }
    }

    private func emoji(_ q: String) {
        if standard.isEmpty { standard = EmojiCatalog.sections() }
        let custom = Picker.customEmoji(for: channel)
        if q.isEmpty { addEmoji("Recent", Picker.recent.compactMap(Picker.parse).filter { e in e.id == 0 || custom.contains { $0.1.contains(e) } }.map { ($0, $0.id == 0 ? "" : $0.name) }, symbol: "clock") }
        for (i, (g, list)) in custom.enumerated() { addEmoji(g.name, list.filter { q.isEmpty || $0.name.lowercased().contains(q) }.map { ($0, $0.name) }, symbol: q.isEmpty && i == 0 ? "star" : nil) }
        for s in standard { addEmoji(s.name, s.items.filter { q.isEmpty || $0.name.contains(q.replacingOccurrences(of: " ", with: "_")) }.map { (Emoji(id: 0, name: $0.emoji), $0.name) }, symbol: q.isEmpty ? s.symbol : nil) }
        if rows.isEmpty { rows = [.header("Nothing found")] }
    }

    private func stickers(_ q: String) {
        let s = Store.shared
        for id in [channel.guildID] + (s.premium > 0 ? s.folders.flatMap(\.guilds).filter { $0 != channel.guildID } : []) {
            guard let g = s.guilds[id] else { continue }
            let list = g.stickers.filter { q.isEmpty || $0.name.lowercased().contains(q) }
            guard !list.isEmpty else { continue }
            rows.append(.header(g.name))
            for i in stride(from: 0, to: list.count, by: 4) { rows.append(.stickers(Array(list[i..<min(i + 4, list.count)]))) }
        }
        if rows.isEmpty { rows = [.header(q.isEmpty ? "No stickers you can use here" : "Nothing found")] }
    }

    private func gifs(_ q: String) {
        request += 1
        let r = request
        if q.isEmpty {
            API.shared.get("/gifs/trending", ["provider": "tenor", "locale": Client.locale, "media_format": "mp4"]) { [weak self] res in
                guard let self, self.request == r, self.tab == .gifs else { return }
                let c = res.json["categories"].map { ($0["name"].text, Picker.full($0["src"].text)) }
                self.rows = c.isEmpty ? [.header(res.ok ? "Type to search" : res.problem)] : stride(from: 0, to: c.count, by: 2).map { .categories(Array(c[$0..<min($0 + 2, c.count)])) }
                self.table.reloadData()
            }
            return
        }
        API.shared.get("/gifs/search", ["q": q, "provider": "tenor", "locale": Client.locale, "media_format": "mp4"]) { [weak self] res in
            guard let self, self.request == r, self.tab == .gifs else { return }
            let l = res.json.map { GIF(url: $0["url"].text, preview: Picker.full($0["preview"].string ?? $0["gif_src"].text), video: Picker.full($0["src"].text), width: $0["width"].int ?? 200, height: $0["height"].int ?? 200) }
            self.rows = l.isEmpty ? [.header(res.ok ? "Nothing found" : res.problem)] : stride(from: 0, to: l.count, by: 2).map { .gifs(Array(l[$0..<min($0 + 2, l.count)])) }
            self.table.reloadData()
        }
    }

    func choose(_ p: Pick) {
        if case .emoji(let e) = p { Picker.remember(e) }
        // Option keeps the picker open for more than one emoji.
        if NSEvent.modifierFlags.contains(.option), case .emoji = p { then(p); return }
        popover.close()
        then(p)
    }

    /// GIFs come as video these days, and so do their previews.
    static func isClip(_ u: String) -> Bool { let p = (u.split(separator: "?").first ?? "").lowercased(); return p.hasSuffix(".mp4") || p.hasSuffix(".webm") || p.hasSuffix(".mov") }
    private static func full(_ u: String) -> String { u.hasPrefix("//") ? "https:" + u : u }

    func search(_ s: String) { search.stringValue = s; reload() }
    func hover(_ s: String) { hint.stringValue = s }

    func numberOfRows(in t: NSTableView) -> Int { rows.count }
    func tableView(_ t: NSTableView, heightOfRow r: Int) -> CGFloat {
        switch rows[r] { case .header: 26; case .emoji: 42; case .stickers: 94; case .gifs: 128; case .categories: 86 }
    }
    func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row: Int) -> NSView? {
        let v = t.makeView(withIdentifier: PickerRow.id, owner: nil) as? PickerRow ?? PickerRow(self)
        v.show(rows[row])
        return v
    }
}

private final class PickerRow: NSView {
    static let id = NSUserInterfaceItemIdentifier("p")
    private unowned let picker: Picker
    private var row = Picker.Row.header("")
    private var layers: [ImageLayer] = []
    private var hover = -1
    private var clips: [Int: MotionLayer] = [:]
    private let captions = Captions()

    init(_ p: Picker) {
        picker = p
        super.init(frame: .zero)
        identifier = PickerRow.id
        wantsLayer = true
        captions.wantsLayer = true
        captions.layer!.zPosition = 1
        captions.isHidden = true
        addSubview(captions)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    private var count: Int { switch row { case .header: 0; case .emoji(let l): l.count; case .stickers(let l): l.count; case .gifs(let l): l.count; case .categories(let l): l.count } }
    private var columns: Int { switch row { case .emoji: 9; case .stickers: 4; default: 2 } }
    private func cell(_ i: Int) -> CGRect { let w = 384 / CGFloat(columns); return CGRect(x: CGFloat(i) * w, y: 0, width: w, height: bounds.height).insetBy(dx: 2, dy: 2) }

    func show(_ r: Picker.Row) {
        row = r
        hover = -1
        stopClips()
        var urls: [(String?, Int)] = []
        switch r {
        case .header: break
        case .emoji(let l): urls = l.map { ($0.0.id == 0 ? $0.0.picture() : CDN.emoji($0.0.id), 48) }
        case .stickers(let l): urls = l.map { (CDN.sticker($0, pixels: 160), 160) }
        case .gifs(let l): urls = l.map { (Picker.isClip($0.preview) || $0.preview.isEmpty ? nil : $0.preview, 380) }
        case .categories(let l): urls = l.map { (Picker.isClip($0.1) || $0.1.isEmpty ? nil : $0.1, 380) }
        }
        while layers.count < urls.count { let x = ImageLayer(); layer!.addSublayer(x); layers.append(x) }
        for (i, x) in layers.enumerated() {
            guard i < urls.count, let u = urls[i].0 else { x.clear(); x.isHidden = true; continue }
            x.isHidden = false
            x.cornerRadius = columns == 9 ? 0 : 8
            x.contentsGravity = columns == 2 ? .resizeAspectFill : .resizeAspect
            x.show(u, pixels: urls[i].1)
        }
        if case .categories(let l) = r { captions.list = l.indices.map { (l[$0].0, cell($0).insetBy(dx: 2, dy: 2)) }; captions.isHidden = false } else { captions.isHidden = true }
        if window != nil { startClips() }
        needsLayout = true
        needsDisplay = true
    }

    /// Everything on screen moves, as you'd expect from GIFs. Rows that scroll away or close let go of their players.
    private func startClips() {
        guard clips.isEmpty else { return }
        var urls: [String] = []
        switch row {
        case .gifs(let l): urls = l.map { $0.video.isEmpty ? $0.preview : $0.video }
        case .categories(let l): urls = l.map(\.1)
        default: return
        }
        for (i, u) in urls.enumerated() where Picker.isClip(u) {
            let m = MotionLayer(u, still: true)
            m.cornerRadius = 8
            layer!.addSublayer(m)
            clips[i] = m
        }
        needsLayout = true
    }
    private func stopClips() { clips.values.forEach { $0.stop(); $0.removeFromSuperlayer() }; clips = [:] }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if window == nil { stopClips() } else { startClips() } }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, x) in layers.enumerated() where i < count { x.frame = columns == 9 ? cell(i).insetBy(dx: 4, dy: 4) : cell(i).insetBy(dx: 2, dy: 2) }
        for (i, m) in clips { m.frame = cell(i).insetBy(dx: 2, dy: 2) }
        captions.frame = bounds
        if case .categories(let l) = row { captions.list = l.indices.map { (l[$0].0, cell($0).insetBy(dx: 2, dy: 2)) } }
        CATransaction.commit()
    }

    override func draw(_ d: NSRect) {
        if hover >= 0, hover < count { Theme.strongFill.setFill(); NSBezierPath(roundedRect: cell(hover), xRadius: 9, yRadius: 9).fill() }
        switch row {
        case .header(let s): s.draw(in: CGRect(x: 2, y: 7, width: bounds.width - 10, height: 16), Theme.font(-2, .semibold), Theme.secondary)
        case .emoji(let l): for (i, e) in l.enumerated() where e.0.picture() == nil { e.0.name.draw(in: cell(i).insetBy(dx: -4, dy: 1), .systemFont(ofSize: 25), Theme.text, align: .center) }
        case .categories(let l):
            for i in l.indices { Theme.fill.setFill(); NSBezierPath(roundedRect: cell(i).insetBy(dx: 2, dy: 2), xRadius: 8, yRadius: 8).fill() }
        default: break
        }
    }

    private func index(_ e: NSEvent) -> Int { let p = convert(e.locationInWindow, from: nil); return (0..<count).first { cell($0).contains(p) } ?? -1 }

    override func mouseMoved(with e: NSEvent) {
        let i = index(e)
        guard i != hover else { return }
        hover = i
        needsDisplay = true
        guard i >= 0 else { return }
        switch row {
        case .emoji(let l): picker.hover(l[i].1.isEmpty ? "" : ":\(l[i].1):")
        case .stickers(let l): picker.hover(l[i].name)
        default: break
        }
    }
    override func mouseExited(with e: NSEvent) { hover = -1; needsDisplay = true }
    override func mouseDown(with e: NSEvent) {
        let i = index(e)
        guard i >= 0 else { return }
        switch row {
        case .header: break
        case .emoji(let l): picker.choose(.emoji(l[i].0))
        case .stickers(let l): picker.choose(.sticker(l[i]))
        case .gifs(let l): picker.choose(.gif(l[i].url))
        case .categories(let l): picker.search(l[i].0)
        }
    }
}

/// The names over the GIF categories.
private final class Captions: NSView {
    var list: [(String, CGRect)] = [] { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    override func hitTest(_ p: NSPoint) -> NSView? { nil }
    override func draw(_ d: NSRect) {
        for (s, r) in list {
            NSColor.black.withAlphaComponent(0.45).setFill()
            NSBezierPath(roundedRect: r, xRadius: 8, yRadius: 8).fill()
            s.draw(in: CGRect(x: r.minX + 6, y: r.midY - 9, width: r.width - 12, height: 20), Theme.font(0, .semibold), .white, align: .center)
        }
    }
}
