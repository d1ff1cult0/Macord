import AppKit

/// ⌘K: type a few letters to go anywhere. Also used to pick where to forward something.
final class QuickSwitcher: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    enum Item { case channel(Channel), guild(Guild), person(User) }
    private static var panel: NSPanel?

    private let field = NSTextField()
    private let table = NSTableView()
    private var items: [Item] = []
    private let people: Bool
    private let prompt: String
    private let picked: ((Channel) -> Void)?

    static func show(title: String = "Where to?", people: Bool = false, _ picked: ((Channel) -> Void)? = nil) {
        panel?.close()
        guard let w = Navigator.shared?.window, Store.shared.isReady else { return }
        let p = Floating(contentRect: CGRect(x: 0, y: 0, width: 520, height: 400), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.contentViewController = QuickSwitcher(title, people, picked)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isReleasedWhenClosed = false
        let f = w.frame
        p.setFrame(CGRect(x: f.midX - 260, y: f.maxY - 520, width: 520, height: 400), display: false)
        w.addChildWindow(p, ordered: .above)
        p.makeKeyAndOrderFront(nil)
        panel = p
    }

    private final class Floating: NSPanel {
        override var canBecomeKey: Bool { true }
        override func resignKey() { super.resignKey(); QuickSwitcher.dismiss() }
        override func cancelOperation(_ s: Any?) { QuickSwitcher.dismiss() }
    }

    private static func dismiss() {
        guard let p = panel else { return }
        panel = nil
        p.parent?.removeChildWindow(p)
        p.orderOut(nil)
        p.contentViewController = nil
    }

    private init(_ t: String, _ people: Bool, _ f: ((Channel) -> Void)?) { prompt = t; self.people = people; picked = f; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let back = Panel(Theme.raised, border: Theme.line, radius: 12)
        back.frame = CGRect(x: 0, y: 0, width: 520, height: 400)
        let v = NSView()
        back.contentView = v
        field.placeholderString = people ? "Find someone" : prompt
        field.font = .systemFont(ofSize: 19)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.delegate = self
        table.addTableColumn(NSTableColumn(identifier: .init("c")))
        table.headerView = nil
        table.backgroundColor = .clear
        table.rowHeight = 38
        table.style = .inset
        table.intercellSpacing = .zero
        table.dataSource = self
        table.delegate = self
        table.refusesFirstResponder = true
        table.target = self
        table.action = #selector(choose)
        let s = NSScrollView()
        s.documentView = table
        s.drawsBackground = false
        for x in [field, s] { x.translatesAutoresizingMaskIntoConstraints = false; v.addSubview(x) }
        NSLayoutConstraint.activate([
            field.topAnchor.constraint(equalTo: v.topAnchor, constant: 18), field.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 22), field.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -22),
            s.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 12), s.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 4), s.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -4), s.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -10),
        ])
        view = back
        update()
    }
    override func viewDidAppear() { view.window?.makeFirstResponder(field) }

    func controlTextDidChange(_ n: Notification) { update() }

    private static func score(_ name: String, _ q: String) -> Int? {
        let n = name.lowercased()
        if n == q { return 0 }
        if n.hasPrefix(q) { return 1 }
        if n.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(where: { $0.hasPrefix(q) }) { return 2 }
        if n.contains(q) { return 3 }
        // Letters in order, for typing abbreviations.
        var i = n.startIndex
        for c in q { guard let k = n[i...].firstIndex(of: c) else { return nil }; i = n.index(after: k) }
        return 5
    }

    private func update() {
        let s = Store.shared
        let q = field.stringValue.lowercased().trimmingCharacters(in: .whitespaces)
        if q.isEmpty {
            var recent = Navigator.shared?.recent.compactMap { s.channels[$0] }.filter { $0.id != s.openChannel } ?? []
            for c in s.privateChannels where recent.count < 12 && !recent.contains(where: { $0.id == c.id }) { recent.append(c) }
            items = (people ? s.privateChannels.filter { $0.type == .dm }.prefix(20).map { $0 } : recent).map(Item.channel)
        } else {
            var out: [(Int, Snowflake, Item)] = []
            for c in s.privateChannels where !people || c.type == .dm { if let k = QuickSwitcher.score(s.title(c), q) { out.append((k * 10, c.lastMessageID, .channel(c))) } }
            let known = Set(s.privateChannels.filter { $0.type == .dm }.compactMap(\.recipients.first))
            for (id, r) in s.relationships where r == .friend && !known.contains(id) { if let u = s.user(id), let k = QuickSwitcher.score(s.name(u, in: 0) + " " + u.username, q) { out.append((k * 10 + 1, 0, .person(u))) } }
            if !people {
                for g in s.guilds.values {
                    if picked == nil, let k = QuickSwitcher.score(g.name, q) { out.append((k * 10 + 2, 0, .guild(g))) }
                    for list in [g.channels, g.threads] { for c in list where c.type != .category { if let k = QuickSwitcher.score(c.name, q), s.isVisible(c) { out.append((k * 10 + (g.id == Navigator.shared?.guild ? 1 : 4), c.lastMessageID, .channel(c))) } } }
                }
            }
            items = out.sorted { ($0.0, $1.1) < ($1.0, $0.1) }.prefix(40).map(\.2)
        }
        table.reloadData()
        if !items.isEmpty { table.selectRowIndexes([0], byExtendingSelection: false); table.scrollRowToVisible(0) }
    }

    func control(_ c: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(moveDown(_:)): move(1)
        case #selector(moveUp(_:)): move(-1)
        case #selector(insertNewline(_:)): choose()
        case #selector(cancelOperation(_:)): QuickSwitcher.dismiss()
        default: return false
        }
        return true
    }
    private func move(_ d: Int) { guard !items.isEmpty else { return }; let r = (table.selectedRow + d + items.count) % items.count; table.selectRowIndexes([r], byExtendingSelection: false); table.scrollRowToVisible(r) }

    @objc private func choose() {
        guard let i = items[safe: table.selectedRow] else { return }
        let then = picked ?? { Navigator.shared?.open($0) }
        QuickSwitcher.dismiss()
        switch i {
        case .channel(let c): then(c)
        case .guild(let g): Navigator.shared?.open(guild: g.id)
        case .person(let u): Actions.openDM(u.id, then)
        }
    }

    func numberOfRows(in t: NSTableView) -> Int { items.count }
    func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row: Int) -> NSView? {
        let v = t.makeView(withIdentifier: SimpleCell.id, owner: nil) as? SimpleCell ?? SimpleCell()
        let s = Store.shared
        switch items[row] {
        case .channel(let c):
            if c.type == .dm, let u = c.recipients.first.flatMap(s.user) { v.set(title: s.title(c), detail: u.tag, picture: CDN.avatar(u), glyph: String(u.name.prefix(1)), size: 26, badge: s.mentions(c)) } else if c.type == .group { v.set(title: s.title(c), detail: "Group", picture: CDN.groupIcon(c), glyph: "G", size: 26, badge: s.mentions(c)) } else {
                v.set(title: c.name, detail: s.guilds[c.guildID]?.name ?? "", symbol: ChannelIcon.symbol(c), size: 26, badge: s.mentions(c))
            }
        case .guild(let g): v.set(title: g.name, detail: "Server", picture: CDN.icon(g), glyph: String(g.name.prefix(1)), size: 26)
        case .person(let u): v.set(title: s.name(u, in: 0), detail: u.tag, picture: CDN.avatar(u), glyph: String(u.name.prefix(1)), size: 26)
        }
        return v
    }
}
