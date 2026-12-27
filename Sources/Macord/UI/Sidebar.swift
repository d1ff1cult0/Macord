import AppKit

/// Servers on the left, their channels beside them, and you at the bottom.
final class SidebarController: NSViewController {
    let rail = RailController()
    let channels = ChannelListController()
    private let user = UserPanel()
    private let voice = VoicePanel()

    override func loadView() {
        view = Panel(Theme.base)
        addChild(rail)
        addChild(channels)
        for v in [rail.view, channels.view] { v.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(v) }
        let bottom = NSStackView(views: [voice, user])
        bottom.orientation = .vertical
        bottom.spacing = 0
        // One card across both columns.
        let card = Panel(Theme.raised, border: Theme.line, radius: 8)
        card.contentView = bottom
        card.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(card)
        NSLayoutConstraint.activate([
            rail.view.topAnchor.constraint(equalTo: view.topAnchor), rail.view.leadingAnchor.constraint(equalTo: view.leadingAnchor), rail.view.widthAnchor.constraint(equalToConstant: 66), rail.view.bottomAnchor.constraint(equalTo: card.topAnchor, constant: -8),
            channels.view.topAnchor.constraint(equalTo: view.topAnchor), channels.view.leadingAnchor.constraint(equalTo: rail.view.trailingAnchor), channels.view.trailingAnchor.constraint(equalTo: view.trailingAnchor), channels.view.bottomAnchor.constraint(equalTo: card.topAnchor, constant: -8),
            card.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8), card.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8), card.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -8),
            voice.widthAnchor.constraint(equalTo: bottom.widthAnchor), user.widthAnchor.constraint(equalTo: bottom.widthAnchor),
        ])
    }
}

// MARK: - Servers

final class RailController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    enum Row { case home, dm(Channel), line, folder(GuildFolder, open: Bool), guild(Guild, inside: GuildFolder?), add }

    private let table = ListTable()
    private var rows: [Row] = []
    private var pending = false
    private var openFolders = Set(UserDefaults.standard.stringArray(forKey: "openFolders") ?? [])
    private static let drag = NSPasteboard.PasteboardType("macord.server")

    override func loadView() {
        table.dataSource = self
        table.delegate = self
        table.clicked = { [weak self] in self?.click($0) }
        table.menuFor = { [weak self] in self?.menu($0) }
        table.registerForDraggedTypes([RailController.drag])
        let s = table.scrolling(insets: NSEdgeInsets(top: 4, left: 0, bottom: 6, right: 0))
        s.hasVerticalScroller = false
        view = s
        Store.shared.observe(self) { [weak self] c in
            switch c {
            case .ready, .guilds, .privateChannels, .relationships: self?.reload()
            case .guild(let g), .notificationSettings(let g): self?.refresh(g)
            case .unread(_, let g): if g == 0 { self?.reload() } else { self?.refresh(g) }
            default: break
            }
        }
    }

    func reload() {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.async { [self] in pending = false; rebuild() }
    }

    private func rebuild() {
        let s = Store.shared
        rows = [.home]
        rows += s.privateChannels.filter { s.mentions($0) > 0 && !s.isMuted($0) }.prefix(5).map(Row.dm)
        rows.append(.line)
        for f in s.folders {
            let list = f.guilds.compactMap { s.guilds[$0] }
            if f.isFolder {
                guard !list.isEmpty else { continue }
                let open = openFolders.contains(String(f.id))
                rows.append(.folder(f, open: open))
                if open { rows += list.map { .guild($0, inside: f) } }
            } else { rows += list.map { .guild($0, inside: nil) } }
        }
        rows.append(.add)
        table.reloadData()
    }

    /// Redraws one server, and the folder it's in.
    private func refresh(_ g: Snowflake) {
        for (i, r) in rows.enumerated() {
            switch r {
            case .guild(let x, _) where x.id == g: draw(i)
            case .folder(let f, _) where f.guilds.contains(g): draw(i)
            default: break
            }
        }
    }
    private func draw(_ i: Int) { (table.view(atColumn: 0, row: i, makeIfNecessary: false) as? RailCell)?.show(rows[i]) }

    func selectionChanged() { for i in rows.indices { draw(i) } }

    private func click(_ i: Int) {
        guard let n = Navigator.shared, i < rows.count else { return }
        switch rows[i] {
        case .home: n.openHome()
        case .dm(let c): n.open(c)
        case .line: break
        case .guild(let g, _): n.open(guild: g.id)
        case .add: addMenu(i)
        case .folder(let f, _):
            let k = String(f.id)
            if openFolders.remove(k) == nil { openFolders.insert(k) }
            UserDefaults.standard.set(Array(openFolders), forKey: "openFolders")
            rebuild()
        }
    }

    private func addMenu(_ i: Int) {
        guard let v = table.view(atColumn: 0, row: i, makeIfNecessary: false) else { return }
        NSMenu.of([
            MenuItem("Join a Server…", "link") { Alert.ask("Join a server", "Paste an invite link.", placeholder: "https://discord.gg/…", button: "Continue") { if let c = Actions.inviteCode($0) { Actions.join(c) } else { NSSound.beep() } } },
            MenuItem("Create a Server…", "plus") { Alert.ask("Create a server", placeholder: "Server name", button: "Create") { if !$0.isEmpty { Actions.createServer($0) } } },
        ]).popUp(positioning: nil, at: CGPoint(x: v.bounds.midX, y: v.bounds.midY), in: v)
    }

    private func menu(_ i: Int) -> NSMenu? {
        switch rows[i] {
        case .guild(let g, _): return Menus.guild(g)
        case .dm(let c): return Menus.channel(c)
        case .folder(let f, _):
            let s = Store.shared
            return NSMenu.of([
                MenuItem("Mark Folder as Read", "checkmark") { s.acknowledge(all: f.guilds.compactMap { s.guilds[$0] }.flatMap { $0.channels + $0.threads }) },
                .separator(),
                MenuItem("Rename Folder…", "pencil") { Alert.ask("Rename folder", value: f.name, button: "Save") { name in s.setFolders(s.folders.map { var x = $0; if x.id == f.id { x.name = name }; return x }) } },
                MenuItem("Ungroup", "folder.badge.minus") { s.setFolders(s.folders.flatMap { x in x.id == f.id ? x.guilds.map { GuildFolder(id: 0, name: "", color: 0, guilds: [$0]) } : [x] }) },
            ])
        default: return nil
        }
    }

    // MARK: Dragging

    func tableView(_ t: NSTableView, pasteboardWriterForRow r: Int) -> NSPasteboardWriting? {
        let i = NSPasteboardItem()
        switch rows[r] {
        case .guild(let g, _): i.setString("g\(g.id)", forType: RailController.drag)
        case .folder(let f, _): i.setString("f\(f.id)", forType: RailController.drag)
        default: return nil
        }
        return i
    }

    func tableView(_ t: NSTableView, validateDrop info: NSDraggingInfo, proposedRow r: Int, proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
        guard let s = info.draggingPasteboard.string(forType: RailController.drag) else { return [] }
        if op == .on { switch rows[safe: r] { case .guild(_, let inside)?: return s.hasPrefix("g") && inside == nil ? .move : []; case .folder?: return s.hasPrefix("g") ? .move : []; default: return [] } }
        guard r < rows.count, let line = rows.firstIndex(where: { if case .line = $0 { true } else { false } }), r > line else { return [] }
        if s.hasPrefix("f"), case .guild(_, let f?) = rows[r], f.id != 0, case .guild(_, .some) = rows[r - 1] { return [] }
        return .move
    }

    func tableView(_ t: NSTableView, acceptDrop info: NSDraggingInfo, row r: Int, dropOperation op: NSTableView.DropOperation) -> Bool {
        guard let s = info.draggingPasteboard.string(forType: RailController.drag) else { return false }
        let store = Store.shared
        var list = store.folders
        let single = { (g: Snowflake) in GuildFolder(id: 0, name: "", color: 0, guilds: [g]) }
        if s.hasPrefix("f"), let id = Int64(s.dropFirst()), let from = list.firstIndex(where: { $0.id == id }) {
            var before: Snowflake?
            var beforeFolder: Int64?
            switch rows[r] { case .guild(let g, _): before = g.id; case .folder(let f, _): beforeFolder = f.id; default: break }
            let f = list.remove(at: from)
            let at = list.firstIndex { x in beforeFolder.map { x.id == $0 && x.isFolder } ?? (before.map(x.guilds.contains) ?? false) } ?? list.count
            list.insert(f, at: at)
        } else if let id = UInt64(s.dropFirst()) {
            if op == .on, case .guild(let g, _) = rows[r], g.id == id { return false }
            // Leave a hole where the server was so targets keep their place.
            for i in list.indices { list[i].guilds.removeAll { $0 == id } }
            if op == .on {
                switch rows[r] {
                case .folder(let f, _): if let i = list.firstIndex(where: { $0.id == f.id && $0.isFolder }) { list[i].guilds.append(id) }
                case .guild(let g, _): if let i = list.firstIndex(where: { $0.guilds == [g.id] }) { list[i] = GuildFolder(id: Int64.random(in: 1...Int64(UInt32.max)), name: "", color: 0, guilds: [g.id, id]) }
                default: break
                }
            } else {
                switch rows[r] {
                case .guild(let g, let inside?): if let i = list.firstIndex(where: { $0.id == inside.id }) { list[i].guilds.insert(id, at: list[i].guilds.firstIndex(of: g.id) ?? 0) }
                case .guild(let g, nil): list.insert(single(id), at: list.firstIndex { $0.guilds.contains(g.id) } ?? list.count)
                case .folder(let f, _): list.insert(single(id), at: list.firstIndex { $0.id == f.id && $0.isFolder } ?? list.count)
                default: list.append(single(id))
                }
            }
        }
        store.setFolders(list)
        return true
    }

    func numberOfRows(in t: NSTableView) -> Int { rows.count }
    func tableView(_ t: NSTableView, heightOfRow r: Int) -> CGFloat { if case .line = rows[r] { return 11 }; return 54 }
    func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row: Int) -> NSView? {
        let v = t.makeView(withIdentifier: .init("rail"), owner: nil) as? RailCell ?? RailCell("rail")
        v.show(rows[row])
        return v
    }
}

private final class RailCell: HoverCell {
    private let icon = AvatarView()
    private var minis: [AvatarView] = []
    private var row = RailController.Row.line
    private let marks = RailMarks()

    override init(_ id: String) { super.init(id); icon.isOnBase = true; addSubview(icon); addSubview(marks) }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ r: RailController.Row) {
        row = r
        let s = Store.shared, open = Navigator.shared
        icon.isHidden = true
        minis.forEach { $0.isHidden = true }
        var unread = false, count = 0, selected = false, speaking = false, tip = ""
        switch r {
        case .home:
            selected = open?.guild == 0
            count = s.relationships.values.filter { $0 == .incoming }.count
            tip = "Direct messages"
        case .dm(let c): icon.isHidden = false; icon.show(c); icon.status = nil; count = s.mentions(c); unread = true; tip = s.title(c)
        case .guild(let g, _):
            icon.isHidden = false
            icon.show(g)
            icon.alphaValue = g.unavailable ? 0.4 : 1
            (unread, count) = s.badge(g)
            selected = open?.guild == g.id
            speaking = Voice.shared.channel?.guildID == g.id
            tip = g.unavailable ? g.name + " (unavailable)" : g.name
        case .folder(let f, let o):
            let list = f.guilds.compactMap { s.guilds[$0] }
            for g in list { let (u, n) = s.badge(g); unread = unread || u; count += n }
            if !o {
                selected = list.contains { $0.id == open?.guild }
                for (i, g) in list.prefix(4).enumerated() {
                    if minis.count <= i { let v = AvatarView(); addSubview(v, positioned: .below, relativeTo: marks); minis.append(v) }
                    minis[i].isHidden = false
                    minis[i].show(g)
                }
            } else { unread = false; count = 0 }
            tip = f.name.isEmpty ? list.map(\.name).prefix(4).joined(separator: ", ") : f.name
        case .add: tip = "Add a server"
        case .line: break
        }
        marks.set(unread: unread, count: count, selected: selected, voice: speaking)
        toolTip = tip.isEmpty ? nil : tip
        setAccessibilityLabel(tip + (count > 0 ? ", \(count) mentions" : unread ? ", unread" : ""))
        needsLayout = true
        needsDisplay = true
    }

    private var box: CGRect { CGRect(x: 12, y: 5, width: 44, height: 44) }

    override func layout() {
        super.layout()
        icon.frame = box
        marks.frame = bounds
        for (i, m) in minis.enumerated() { m.frame = CGRect(x: box.minX + 5 + CGFloat(i % 2) * 18, y: box.minY + 5 + CGFloat(i / 2) * 18, width: 16, height: 16) }
    }

    override func hoverChanged() { marks.hovering = hovering }

    override func draw(_ d: NSRect) {
        let accent = NSColor.controlAccentColor
        func tile(_ fill: NSColor) { fill.setFill(); NSBezierPath(roundedRect: box, xRadius: 13, yRadius: 13).fill() }
        switch row {
        case .line: NSColor.separatorColor.setFill(); CGRect(x: 22, y: 5, width: 24, height: 1).fill()
        case .home:
            let on = Navigator.shared?.guild == 0
            tile(on ? accent : hovering ? Theme.strongFill : Theme.fill)
            Theme.draw(symbol: "bubble.left.and.bubble.right.fill", in: box, size: 16, color: on ? .white : Theme.text)
        case .add: tile(hovering ? Theme.strongFill : Theme.fill); Theme.draw(symbol: "plus", in: box, size: 17, color: accent)
        case .folder(let f, let open):
            tile((Theme.color(f.color) ?? accent).withAlphaComponent(0.25))
            if open { Theme.draw(symbol: "folder.fill", in: box, size: 17, color: Theme.color(f.color) ?? accent) }
        case .guild(_, let f?): (Theme.color(f.color) ?? accent).withAlphaComponent(0.1).setFill(); CGRect(x: 7, y: 0, width: 54, height: bounds.height).fill()
        default: break
        }
    }
}

/// Selection pill and badge, above the picture.
private final class RailMarks: NSView {
    private var unread = false, count = 0, selected = false, voice = false
    var hovering = false { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    override func hitTest(_ p: NSPoint) -> NSView? { nil }
    func set(unread: Bool, count: Int, selected: Bool, voice: Bool) { (self.unread, self.count, self.selected, self.voice) = (unread, count, selected, voice); needsDisplay = true }

    override func draw(_ d: NSRect) {
        let h: CGFloat = selected ? 30 : hovering && bounds.height > 20 ? 16 : unread ? 8 : 0
        if h > 0 { Theme.text.setFill(); NSBezierPath(roundedRect: CGRect(x: 2, y: bounds.midY - h / 2, width: 4, height: h), xRadius: 2, yRadius: 2).fill() }
        if count > 0 { Badges.draw(count, right: 62, midY: 43) }
        if voice {
            NSColor.systemGreen.setFill()
            NSBezierPath(ovalIn: CGRect(x: 44, y: 2, width: 17, height: 17)).fill()
            Theme.draw(symbol: "speaker.wave.2.fill", in: CGRect(x: 44, y: 2, width: 17, height: 17), size: 8, color: .white)
        }
    }
}

// MARK: - Channels

final class ChannelListController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    enum Row {
        case friends, requests(Int), heading(String), dm(Channel), category(Channel, open: Bool), channel(Channel), thread(Channel), person(User, VoiceState, Channel), loading
        var key: String {
            switch self {
            case .friends: "f"; case .requests: "r"; case .heading(let h): "h" + h; case .dm(let c), .channel(let c), .thread(let c): "c\(c.id)"
            case .category(let c, _): "k\(c.id)"; case .person(let u, _, let c): "p\(u.id)-\(c.id)"; case .loading: "l"
            }
        }
    }

    private let table = ListTable()
    private let heading = NSTextField(labelWithString: "")
    private var menuButton: IconButton!
    private var find: TextButton!
    private var rows: [Row] = []
    private var index: [Snowflake: Int] = [:]
    private var pending = false
    private var guild: Snowflake { Navigator.shared?.guild ?? 0 }

    override func loadView() {
        view = NSView()
        table.dataSource = self
        table.delegate = self
        table.clicked = { [weak self] in self?.click($0) }
        table.menuFor = { [weak self] in self?.menu($0) }
        heading.font = .systemFont(ofSize: 15, weight: .bold)
        heading.lineBreakMode = .byTruncatingTail
        heading.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        menuButton = IconButton("chevron.down", "Server menu", size: 12) { [weak self] in self?.headerMenu() }
        let scroll = table.scrolling(insets: NSEdgeInsets(top: 8, left: 0, bottom: 6, right: 0))
        find = TextButton("Find or start a conversation") { QuickSwitcher.show() }
        find.controlSize = .regular
        let line = Panel(Theme.line)
        for v in [heading, menuButton!, find!, scroll, line] { v.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(v) }
        NSLayoutConstraint.activate([
            line.topAnchor.constraint(equalTo: view.topAnchor, constant: HeaderBar.height - 1), line.heightAnchor.constraint(equalToConstant: 1), line.leadingAnchor.constraint(equalTo: view.leadingAnchor), line.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            heading.centerYAnchor.constraint(equalTo: view.topAnchor, constant: HeaderBar.height / 2), heading.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            menuButton.leadingAnchor.constraint(greaterThanOrEqualTo: heading.trailingAnchor, constant: 4), menuButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8), menuButton.centerYAnchor.constraint(equalTo: heading.centerYAnchor), menuButton.widthAnchor.constraint(equalToConstant: 26), menuButton.heightAnchor.constraint(equalToConstant: 26),
            find.centerYAnchor.constraint(equalTo: heading.centerYAnchor), find.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4), find.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            scroll.topAnchor.constraint(equalTo: line.bottomAnchor), scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor), scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        Store.shared.observe(self) { [weak self] c in self?.changed(c) }
    }

    private func changed(_ c: Change) {
        switch c {
        case .ready, .guilds: reload()
        case .guild(let g) where g == guild, .voice(guild: let g) where g == guild, .notificationSettings(let g) where g == guild: reload()
        case .privateChannels, .relationships: if guild == 0 { reload() }
        case .channel(let id): if index[id] != nil { reload() }
        case .unread(let id, let g) where g == guild: if index[id] == nil || g == 0 { reload() } else { redraw(id) }
        case .presence(let u) where guild == 0: if let i = rows.firstIndex(where: { if case .dm(let c) = $0 { c.type == .dm && c.recipients.first == u } else { false } }) { draw(i) }
        case .call(let id): if guild == 0 { redraw(id) }
        default: break
        }
    }

    private func redraw(_ id: Snowflake) { if let i = index[id] { draw(i) } }
    private func draw(_ i: Int) { (table.view(atColumn: 0, row: i, makeIfNecessary: false) as? ChannelCell)?.show(rows[i]) }

    func reload(scrollToTop: Bool = false) {
        if scrollToTop { rebuild(); table.scroll(CGPoint(x: 0, y: -8)); return }
        guard !pending else { return }
        pending = true
        DispatchQueue.main.async { [self] in pending = false; rebuild() }
    }

    func selectionChanged() { rebuild(); if let i = index[Store.shared.openChannel] { table.scrollRowToVisible(i) } }

    private func rebuild() {
        let s = Store.shared
        var out: [Row] = []
        if let g = s.guilds[guild] {
            heading.stringValue = g.name
            find.isHidden = true
            heading.isHidden = false
            menuButton.isHidden = false
            menuButton.set("chevron.down", "Server menu", size: 12)
            let threads = Dictionary(grouping: g.threads.filter { $0.thread?.joined ?? false && !($0.thread?.archived ?? false) }, by: \.parentID)
            for (cat, list) in s.sidebar(g) {
                let open = cat.map { !(s.guildSettings[g.id]?.overrides[$0.id]?.collapsed ?? false) } ?? true
                if let cat { out.append(.category(cat, open: open)) }
                for c in list {
                    let people = c.type.isVoice ? s.occupants(c) : []
                    if !open, c.id != s.openChannel, s.mentions(c) == 0, !(s.isUnread(c) && !s.isMuted(c)), people.isEmpty { continue }
                    out.append(.channel(c))
                    out += people.map { .person($0.user, $0.state, c) }
                    for t in (threads[c.id] ?? []).sorted(by: { $0.lastMessageID > $1.lastMessageID }) { out.append(.thread(t)) }
                }
                // A thread opened without joining it still shows where you are.
            }
            if let c = s.channels[s.openChannel], c.type.isThread, c.guildID == g.id, !(c.thread?.joined ?? false), let i = out.firstIndex(where: { $0.key == "c\(c.parentID)" }) { out.insert(.thread(c), at: i + 1) }
        } else {
            menuButton.isHidden = true
            heading.stringValue = " "
            find.isHidden = false
            let waiting = s.privateChannels.filter { $0.isRequest || $0.spam }.count
            out = s.isReady ? [.friends] + (waiting > 0 ? [.requests(waiting)] : []) + [.heading("Direct Messages")] : [.loading]
            out += s.privateChannels.filter { !($0.spam || $0.isRequest) || s.openChannel == $0.id }.map(Row.dm)
        }
        let same = out.map(\.key) == rows.map(\.key)
        rows = out
        index = [:]
        for (i, r) in rows.enumerated() { switch r { case .dm(let c), .channel(let c), .thread(let c): index[c.id] = i; default: break } }
        if same { table.enumerateAvailableRowViews { _, i in self.draw(i) } } else { table.reloadData() }
    }

    private func click(_ i: Int) {
        guard let n = Navigator.shared, i < rows.count else { return }
        switch rows[i] {
        case .friends: n.openFriends()
        case .requests: n.openFriends(requests: true)
        case .heading: QuickSwitcher.show(people: true)
        case .dm(let c), .thread(let c): n.open(c)
        case .channel(let c):
            if c.type.isVoice, Voice.shared.channel?.id != c.id { Voice.shared.join(c) }
            n.open(c)
        case .category(let c, let open): Store.shared.setCollapsed(c, open); rebuild()
        case .person(let u, _, _): n.profile(u, from: table, rect: table.rect(ofRow: i))
        default: break
        }
    }

    private func menu(_ i: Int) -> NSMenu? {
        switch rows[i] {
        case .dm(let c), .channel(let c), .thread(let c): Menus.channel(c)
        case .category(let c, _): Menus.category(c)
        case .person(let u, _, let c): Menus.user(u, guild: c.guildID, voice: c)
        default: nil
        }
    }

    private func headerMenu() {
        if let g = Store.shared.guilds[guild] { Menus.guild(g).popUp(positioning: nil, at: CGPoint(x: 0, y: 28), in: menuButton) }
    }

    func numberOfRows(in t: NSTableView) -> Int { rows.count }
    func tableView(_ t: NSTableView, heightOfRow r: Int) -> CGFloat {
        switch rows[r] { case .dm: 46; case .category, .heading: 30; case .person: 28; case .friends, .requests: 40; case .thread: 28; default: 32 }
    }
    func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row: Int) -> NSView? {
        let id = if case .dm = rows[row] { "dm" } else if case .person = rows[row] { "dm" } else { "ch" }
        let v = t.makeView(withIdentifier: .init(id), owner: nil) as? ChannelCell ?? ChannelCell(id)
        v.show(rows[row])
        return v
    }
}

extension ChannelListController {
    /// Redraws just the people in voice channels.
    func speakingChanged() {
        let r = table.rows(in: table.visibleRect)
        for i in r.lowerBound..<r.upperBound { if let row = rows[safe: i], case .person = row { table.view(atColumn: 0, row: i, makeIfNecessary: false)?.needsDisplay = true } }
    }
}

final class ChannelCell: HoverCell {
    private var row = ChannelListController.Row.loading
    private var avatar: AvatarView?
    private var close: IconButton?

    func show(_ r: ChannelListController.Row) {
        row = r
        if identifier?.rawValue == "dm", avatar == nil { avatar = AvatarView(); avatar!.isOnBase = true; addSubview(avatar!) }
        switch r {
        case .dm(let c): avatar?.show(c); setAccessibilityLabel(Store.shared.title(c))
        case .person(let u, _, let c): avatar?.show(u, guild: c.guildID); setAccessibilityLabel(Store.shared.name(u, in: c.guildID))
        case .channel(let c), .thread(let c), .category(let c, _): setAccessibilityLabel(Store.shared.title(c))
        default: break
        }
        close?.isHidden = true
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        if case .person = row { avatar?.frame = CGRect(x: 30, y: 4, width: 20, height: 20) } else { avatar?.frame = CGRect(x: 10, y: 7, width: 32, height: 32) }
        close?.frame = CGRect(x: bounds.width - 34, y: bounds.midY - 11, width: 22, height: 22)
    }

    override func hoverChanged() {
        guard case .dm(let c) = row else { return }
        if close == nil, hovering {
            close = IconButton("xmark", "Close", size: 10) { [weak self] in
                guard case .dm(let c)? = self?.row else { return }
                if c.type == .group { Alert.confirm("Leave this group?", "You'll need a new invitation to come back.", "Leave") { Actions.close(c) } } else { Actions.close(c) }
            }
            addSubview(close!)
            needsLayout = true
        }
        close?.isHidden = !hovering || Store.shared.mentions(c) > 0
    }

    override func draw(_ d: NSRect) {
        let s = Store.shared
        let pad = CGRect(x: 4, y: 1, width: bounds.width - 10, height: bounds.height - 2)
        func line(_ name: String, x: CGFloat, font: NSFont, color: NSColor, right: CGFloat, y: CGFloat? = nil) {
            let h = ceil(font.boundingRectForFont.height)
            name.draw(in: CGRect(x: x, y: y ?? (bounds.height - h) / 2 + 1, width: max(0, right - x), height: h), font, color)
        }
        switch row {
        case .loading: line("Connecting…", x: 12, font: Theme.font(), color: Theme.secondary, right: bounds.width)
        case .requests(let n):
            background(selected: false, pad)
            Theme.draw(symbol: "envelope.fill", in: CGRect(x: 10, y: 0, width: 32, height: bounds.height), size: 14, color: Theme.secondary)
            line("Message Requests", x: 52, font: Theme.font(0, .medium), color: hovering ? Theme.text : Theme.secondary, right: bounds.width - 40)
            Badges.draw(n, right: bounds.width - 14, midY: bounds.midY)
        case .heading(let h):
            line(h, x: 12, font: Theme.font(-1.5, .medium), color: hovering ? Theme.text : Theme.secondary, right: bounds.width - 30, y: 9)
            Theme.draw(symbol: "plus", in: CGRect(x: bounds.width - 32, y: 8, width: 20, height: 18), size: 11, color: hovering ? Theme.text : Theme.secondary)
        case .friends:
            background(selected: Navigator.shared?.showsFriends ?? false, pad)
            Theme.draw(symbol: "person.2.fill", in: CGRect(x: 10, y: 0, width: 32, height: bounds.height), size: 14, color: Theme.secondary)
            line("Friends", x: 52, font: Theme.font(0, .medium), color: Theme.text, right: bounds.width - 40)
            let n = s.relationships.values.filter { $0 == .incoming }.count
            if n > 0 { Badges.draw(n, right: bounds.width - 14, midY: bounds.midY) }
        case .dm(let c):
            let open = c.id == s.openChannel, n = s.mentions(c), muted = s.isMuted(c), bold = s.isUnread(c) && !muted
            background(selected: open, pad)
            let right = n > 0 ? bounds.width - 40 : hovering ? bounds.width - 38 : bounds.width - 16
            var sub: String?
            if s.calls[c.id].map({ !$0.voice.isEmpty }) ?? false { sub = "In a call" } else if c.type == .group { sub = "\(c.recipients.count + 1) members" } else if let u = c.recipients.first { sub = s.presences[u]?.summary }
            let color = bold || open ? Theme.text : muted ? Theme.tertiary : Theme.secondary
            if let sub, !sub.isEmpty {
                line(s.title(c), x: 52, font: Theme.font(-0.5, bold ? .semibold : .medium), color: color, right: right, y: 6)
                line(sub, x: 52, font: Theme.font(-3), color: Theme.tertiary, right: right, y: 24)
            } else { line(s.title(c), x: 52, font: Theme.font(-0.5, bold ? .semibold : .medium), color: color, right: right) }
            if c.type == .dm, let u = c.recipients.first.flatMap(s.user), let tag = u.badge {
                let f = Theme.font(-0.5, bold ? .semibold : .medium)
                let x = 52 + ceil(s.title(c).size(f).width) + 6
                if x + 44 < right { TagChip.draw(tag, x: x, midY: sub?.isEmpty ?? true ? bounds.midY : 15) }
            }
            if n > 0 { Badges.draw(n, right: bounds.width - 14, midY: bounds.midY) }
        case .category(let c, let open):
            Theme.draw(symbol: open ? "chevron.down" : "chevron.right", in: CGRect(x: 6, y: 10, width: 12, height: 14), size: 7, weight: .bold, color: Theme.secondary)
            line(c.name, x: 21, font: Theme.font(-2.5, .semibold), color: hovering ? Theme.text : Theme.secondary, right: bounds.width - 12, y: 10)
        case .channel(let c), .thread(let c):
            let isThread = c.type.isThread
            let open = c.id == s.openChannel, n = s.mentions(c), muted = s.isMuted(c), bold = s.isUnread(c) && !muted
            let x: CGFloat = isThread ? 32 : 10
            background(selected: open, isThread ? CGRect(x: 26, y: 1, width: bounds.width - 32, height: bounds.height - 2) : pad)
            let connected = Voice.shared.channel?.id == c.id
            let color = open || bold || hovering ? Theme.text : muted ? Theme.tertiary : Theme.secondary
            if bold, !open { Theme.text.setFill(); NSBezierPath(ovalIn: CGRect(x: 0, y: bounds.midY - 3, width: 6, height: 6)).fill() }
            Theme.draw(symbol: c.id == s.guilds[c.guildID]?.rulesChannel ? "text.book.closed" : ChannelIcon.symbol(c), in: CGRect(x: x, y: 0, width: 18, height: bounds.height), size: isThread ? 10 : 12, color: connected ? .systemGreen : Theme.secondary)
            var right = bounds.width - 14
            if n > 0 { right -= Badges.draw(n, right: right, midY: bounds.midY) + 5 }
            if c.type.isVoice, c.userLimit > 0 {
                let t = "\(s.occupants(c).count)/\(c.userLimit)", w = t.size(Theme.font(-3)).width
                t.draw(in: CGRect(x: right - w, y: bounds.midY - 7, width: w + 2, height: 15), Theme.font(-3), Theme.tertiary)
                right -= w + 5
            }
            if c.type != .category, !isThread, !c.type.isVoice, isPrivate(c, s) { Theme.draw(symbol: "lock.fill", in: CGRect(x: x + 11, y: bounds.midY - 8, width: 8, height: 8), size: 6, color: Theme.secondary) }
            line(c.name, x: x + 25, font: Theme.font(isThread ? -1 : -0.5, bold ? .semibold : .medium), color: color, right: right)
        case .person(let u, let v, let c):
            background(selected: false, CGRect(x: 26, y: 1, width: bounds.width - 32, height: bounds.height - 2))
            if Voice.shared.isSpeaking(u.id) { NSColor.systemGreen.setStroke(); let p = NSBezierPath(ovalIn: CGRect(x: 28.5, y: 2.5, width: 23, height: 23)); p.lineWidth = 2; p.stroke() }
            var right = bounds.width - 14
            for (on, name, color) in [(v.stream, "display", NSColor.systemRed), (v.video, "video.fill", Theme.secondary), (v.selfDeaf || v.deaf, "speaker.slash.fill", v.deaf ? .systemRed : Theme.secondary), (v.selfMute || v.mute, "mic.slash.fill", v.mute ? .systemRed : Theme.secondary)] where on {
                Theme.draw(symbol: name, in: CGRect(x: right - 14, y: 0, width: 14, height: bounds.height), size: 9, color: color)
                right -= 18
            }
            line(s.name(u, in: c.guildID), x: 57, font: Theme.font(-1.5), color: Theme.secondary, right: right)
        }
    }

    private func isPrivate(_ c: Channel, _ s: Store) -> Bool { c.overwrites.contains { $0.id == c.guildID && $0.deny & Permission.view != 0 } }
}

// MARK: - You

final class UserPanel: NSView {
    private var avatar: AvatarView!
    private let name = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private var mic: IconButton!
    private var ears: IconButton!

    init() {
        super.init(frame: .zero)
        avatar = AvatarView(size: 32) { [weak self] in self?.menu() }
        mic = IconButton("mic.fill", "Mute", size: 13) { Voice.shared.toggleMute() }
        ears = IconButton("headphones", "Deafen", size: 13) { Voice.shared.toggleDeafen() }
        let gear = IconButton("gearshape.fill", "Settings", size: 13) { SettingsWindow.show() }
        name.font = .systemFont(ofSize: 13, weight: .semibold)
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = Theme.secondary
        for l in [name, detail] { l.lineBreakMode = .byTruncatingTail; l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
        let text = NSStackView(views: [name, detail])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 0
        text.setHuggingPriority(.init(1), for: .horizontal)
        for b in [mic!, ears!, gear] { b.widthAnchor.constraint(equalToConstant: 28).isActive = true; b.heightAnchor.constraint(equalToConstant: 28).isActive = true }
        let row = NSStackView(views: [avatar, text, mic, ears, gear])
        row.spacing = 2
        row.setCustomSpacing(9, after: avatar)
        pin(row, NSEdgeInsets(top: 9, left: 10, bottom: 9, right: 8))
        text.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(tapped)))
        Store.shared.observe(self) { [weak self] c in switch c { case .ready, .me, .connection: self?.refresh(); default: break } }
        Voice.shared.observe(self) { [weak self] in self?.refresh() }
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func refresh() {
        let s = Store.shared, v = Voice.shared
        guard s.isReady, let me = s.me else { name.stringValue = s.connection == .idle ? "Offline" : "Connecting…"; detail.stringValue = ""; return }
        name.stringValue = me.name
        avatar.show(me, status: s.status)
        var custom = ""
        if let c = s.customStatus {
            if let e = c.emoji, e.id == 0 { custom = e.name + " " }
            custom += c.text
        }
        detail.stringValue = s.connection != .connected ? "Reconnecting…" : custom.isEmpty ? s.status.label : custom
        mic.set(v.muted ? "mic.slash.fill" : "mic.fill", v.muted ? "Unmute" : "Mute", tint: v.muted ? Theme.danger : Theme.secondary, size: 13)
        ears.set(v.deafened ? "headphones.slash" : "headphones", v.deafened ? "Undeafen" : "Deafen", tint: v.deafened ? Theme.danger : Theme.secondary, size: 13)
    }

    @objc private func tapped() { menu() }

    private func menu() {
        let s = Store.shared
        guard s.isReady else { return }
        let states: [Status] = [.online, .idle, .dnd, .invisible]
        var items: [NSMenuItem?] = states.map { st in
            let i = MenuItem(st.label, on: s.status == st) { s.setStatus(st) }
            i.image = Theme.symbol(st == .invisible ? "circle" : "circle.fill", 10, .regular, Theme.statusColor(st))
            return i
        }
        items += [.separator(), MenuItem("Set Custom Status…", "face.smiling") { StatusEditor().present(in: NSApp.mainWindow) }]
        if s.customStatus != nil { items.append(MenuItem("Clear Custom Status", "xmark.circle") { s.setCustomStatus("", emoji: nil, until: nil) }) }
        items += [.separator(), MenuItem("Your Profile", "person.crop.circle") { [weak self] in if let self { Navigator.shared?.profile(s.me, from: self.avatar) } }, MenuItem("Copy Username", "doc.on.doc") { Actions.copy(s.me.tag) }]
        NSMenu.of(items).popUp(positioning: nil, at: CGPoint(x: 0, y: avatar.bounds.height + 6), in: avatar)
    }
}

final class StatusEditor: SheetController {
    private var text: NSTextField!
    private var emoji: Emoji?
    private var pick: NSButton!
    private let until = NSPopUpButton()

    init() { super.init("Set a custom status", confirm: "Save") }
    required init?(coder: NSCoder) { fatalError() }

    override func build() {
        let c = Store.shared.customStatus
        emoji = c?.emoji
        text = field("What's going on?", c?.text ?? "")
        pick = NSButton(title: emoji.map { $0.id == 0 ? $0.name : ":\($0.name):" } ?? "🙂", target: self, action: #selector(choose))
        let row = NSStackView(views: [pick, text])
        add(row)
        until.addItems(withTitles: ["Don't clear", "30 minutes", "1 hour", "4 hours", "Today"])
        add(NSStackView(views: [label("Clear after"), until, NSView()]))
    }

    @objc private func choose() {
        guard let c = Store.shared.privateChannels.first ?? Store.shared.guilds.values.first?.channels.first else { return }
        Picker.show(.emoji, for: c, from: pick, only: true) { [weak self] p in if case .emoji(let e) = p { self?.emoji = e; self?.pick.title = e.id == 0 ? e.name : ":\(e.name):" } }
    }

    override func submit() {
        let end: Date? = switch until.indexOfSelectedItem { case 1: Date() + 1800; case 2: Date() + 3600; case 3: Date() + 14400; case 4: Calendar.current.startOfDay(for: Date() + 86400); default: nil }
        Store.shared.setCustomStatus(String(text.stringValue.prefix(128)), emoji: emoji, until: end)
        close()
    }
}

/// Shows while connected to voice.
final class VoicePanel: NSView {
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        title.font = .systemFont(ofSize: 12, weight: .semibold)
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = Theme.secondary
        for l in [title, detail] { l.lineBreakMode = .byTruncatingTail; l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
        let text = NSStackView(views: [title, detail])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 0
        text.setHuggingPriority(.init(1), for: .horizontal)
        let end = IconButton("phone.down.fill", "Leave", size: 13) { Voice.shared.leave() }
        end.contentTintColor = Theme.danger
        end.widthAnchor.constraint(equalToConstant: 30).isActive = true
        let row = NSStackView(views: [text, end])
        pin(row, NSEdgeInsets(top: 10, left: 14, bottom: 2, right: 8))
        text.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(open)))
        Voice.shared.observe(self) { [weak self] in self?.refresh() }
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func open() { if let c = Voice.shared.channel { Navigator.shared?.open(c) } }

    private func refresh() {
        let v = Voice.shared
        isHidden = v.channel == nil
        guard let c = v.channel else { return }
        title.stringValue = v.stateText
        title.textColor = v.isConnected ? .systemGreen : .systemOrange
        let g = Store.shared.guilds[c.guildID]
        detail.stringValue = Store.shared.title(c) + (g.map { " · " + $0.name } ?? "")
        toolTip = v.isPrivate ? "End-to-end encrypted" : nil
    }
}
