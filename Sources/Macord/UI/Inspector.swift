import AppKit

/// The right-hand side: members, search results, pins, threads or the inbox.
final class InspectorController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, MessageListDelegate {
    enum Mode: Equatable { case members, pins, inbox, threads, search(String) }
    enum Row { case group(String, Int), person(Snowflake), activity(Snowflake), loading, thread(Channel), more, text(String) }

    private(set) var mode = Mode.members
    private let heading = NSTextField(labelWithString: "")
    private var close: IconButton!
    private let table = ListTable()
    private var tableScroll: NSScrollView!
    private var results: MessageList?
    private let foot = NSStackView()
    private var rows: [Row] = []
    private var pending = false
    private var token = 0
    private var offset = 0, total = 0
    private var found: [Message] = []
    private var threads: [Channel] = []

    override func loadView() {
        view = Panel(Theme.chat)
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        heading.lineBreakMode = .byTruncatingTail
        close = IconButton("xmark", "Back to members", size: 11) { Navigator.shared?.inspect(.members) }
        table.dataSource = self
        table.delegate = self
        table.clicked = { [weak self] in self?.click($0) }
        table.menuFor = { [weak self] i in
            guard let self, let r = self.rows[safe: i] else { return nil }
            if case .activity(let id) = r, let u = Store.shared.user(id) { return Menus.user(u, guild: 0, voice: nil) }
            if case .person(let id) = r, let u = Store.shared.user(id) { return Menus.user(u, guild: Navigator.shared?.guild ?? 0, voice: nil) }
            if case .thread(let c) = r { return Menus.channel(c) }
            return nil
        }
        tableScroll = table.scrolling()
        foot.spacing = 8
        for v in [heading, close!, tableScroll!, foot] { v.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(v) }
        NSLayoutConstraint.activate([
            heading.topAnchor.constraint(equalTo: view.topAnchor, constant: 14), heading.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14), heading.trailingAnchor.constraint(lessThanOrEqualTo: close.leadingAnchor, constant: -4),
            close.centerYAnchor.constraint(equalTo: heading.centerYAnchor), close.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10), close.widthAnchor.constraint(equalToConstant: 24), close.heightAnchor.constraint(equalToConstant: 24),
            tableScroll.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 8), tableScroll.leadingAnchor.constraint(equalTo: view.leadingAnchor), tableScroll.trailingAnchor.constraint(equalTo: view.trailingAnchor), tableScroll.bottomAnchor.constraint(equalTo: foot.topAnchor),
            foot.centerXAnchor.constraint(equalTo: view.centerXAnchor), foot.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -6),
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: tableScroll.contentView)
        tableScroll.contentView.postsBoundsChangedNotifications = true
        Store.shared.observe(self) { [weak self] c in
            guard let self, self.mode == .members, self.isShown else { return }
            switch c {
            case .members(let g), .guild(let g): if g == Navigator.shared?.guild { self.reload() }
            case .privateChannels: self.reload()
            case .presence(let u) where Navigator.shared?.showsFriends ?? false: if Store.shared.relationships[u] == .friend { self.reload() }
            case .relationships: if Navigator.shared?.showsFriends ?? false { self.reload() }
            case .presence(let u): if let i = self.rows.firstIndex(where: { if case .person(u) = $0 { true } else { false } }) { (self.table.view(atColumn: 0, row: i, makeIfNecessary: false) as? PersonCell)?.show(u, Navigator.shared?.channel) }
            default: break
            }
        }
        show(.members)
    }

    private var isShown: Bool { Navigator.shared?.inspectorVisible ?? false }

    func show(_ m: Mode) {
        mode = m
        token += 1
        offset = 0
        foot.arrangedSubviews.forEach { $0.removeFromSuperview() }
        close.isHidden = m == .members
        switch m {
        case .members, .threads: results?.removeFromSuperview(); results = nil; tableScroll.isHidden = false
        default:
            if results == nil {
                let l = MessageList()
                l.isResults = true
                l.delegate = self
                l.onOpen = { m in Navigator.shared?.jump(guild: Store.shared.channels[m.channelID]?.guildID ?? 0, channel: m.channelID, message: m.id) }
                l.translatesAutoresizingMaskIntoConstraints = false
                view.addSubview(l)
                NSLayoutConstraint.activate([l.topAnchor.constraint(equalTo: tableScroll.topAnchor), l.bottomAnchor.constraint(equalTo: tableScroll.bottomAnchor), l.leadingAnchor.constraint(equalTo: view.leadingAnchor), l.trailingAnchor.constraint(equalTo: view.trailingAnchor)])
                results = l
            }
            results!.show([], guild: nil, newAfter: 0, reset: true)
            tableScroll.isHidden = true
        }
        rows = []
        table.reloadData()
        load()
    }

    /// Called when another channel opens.
    func channelChanged() {
        switch mode {
        case .members: rebuild(); table.scroll(.zero)
        case .pins, .threads: show(mode)
        default: break
        }
    }

    func releaseMemory() { results?.releaseMemory() }

    private func load() {
        guard let c = Navigator.shared?.channel ?? nil else { if mode == .inbox { inbox() } else { rebuild() }; return }
        let t = token
        switch mode {
        case .members: rebuild()
        case .inbox: inbox()
        case .pins:
            heading.stringValue = "Pinned messages"
            API.shared.get("/channels/\(c.id)/messages/pins", ["limit": "50"]) { [weak self] r in
                guard let self, self.token == t else { return }
                let list = r.json["items"].isArray ? r.json["items"].map { Message($0["message"], channel: c.id, store: .shared) } : r.json.map { Message($0, channel: c.id, store: .shared) }
                self.present(list, empty: r.ok ? "Nothing is pinned here" : r.problem)
            }
        case .threads: loadThreads(c, more: false)
        case .search(let q): search(q, c)
        }
    }

    private func present(_ list: [Message], empty: String) {
        found = list
        if list.isEmpty { heading.stringValue = empty }
        let one = Set(list.compactMap { Store.shared.channels[$0.channelID]?.guildID })
        results?.show(list, guild: one.count == 1 ? Store.shared.guilds[one.first!] : nil, newAfter: 0, reset: true)
        results?.scroll(to: list.first?.id ?? 0, highlight: false)
    }

    private func inbox() {
        heading.stringValue = "Recent mentions"
        let t = token
        API.shared.get("/users/@me/mentions", ["limit": "25", "roles": "true", "everyone": "true"]) { [weak self] r in
            guard let self, self.token == t else { return }
            self.present(r.json.map { Message($0, store: .shared) }, empty: r.ok ? "Nobody mentioned you lately" : r.problem)
        }
    }

    // MARK: Search

    /// Understands from: in: has: mentions: before: after: and pinned: next to plain words.
    static func parse(_ q: String, guild: Snowflake) -> [(String, String)] {
        let s = Store.shared
        var out: [(String, String)] = [], words: [String] = []
        func person(_ n: String) -> Snowflake? {
            let n = n.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "@"))
            if n == "me" { return s.me.id }
            return s.users.values.first { $0.username.lowercased() == n }?.id ?? s.users.values.first { s.name($0, in: guild).lowercased().hasPrefix(n) }?.id
        }
        let day = DateFormatter()
        day.dateFormat = "yyyy-MM-dd"
        for w in q.split(separator: " ").map(String.init) {
            let p = w.split(separator: ":", maxSplits: 1).map(String.init)
            guard p.count == 2, !p[1].isEmpty else { words.append(w); continue }
            switch p[0].lowercased() {
            case "from": out.append(("author_id", String(person(p[1]) ?? 0)))
            case "mentions": out.append(("mentions", String(person(p[1]) ?? 0)))
            case "in": if let c = s.guilds[guild]?.channels.first(where: { $0.name == p[1].trimmingCharacters(in: CharacterSet(charactersIn: "#")) }) { out.append(("channel_id", String(c.id))) }
            case "has": out.append(("has", p[1].lowercased()))
            case "pinned": out.append(("pinned", p[1]))
            case "before": if let d = day.date(from: p[1]) { out.append(("max_id", String(Snowflake.at(d)))) }
            case "after": if let d = day.date(from: p[1]) { out.append(("min_id", String(Snowflake.at(d + 86400)))) }
            default: words.append(w)
            }
        }
        if !words.isEmpty { out.append(("content", words.joined(separator: " "))) }
        return out
    }

    private func search(_ q: String, _ c: Channel) {
        heading.stringValue = "Searching…"
        let t = token, at = offset
        let base = c.guildID != 0 ? "/guilds/\(c.guildID)" : "/channels/\(c.id)"
        var parts = InspectorController.parse(q, guild: c.guildID).map { "\($0.0)=\(API.escape($0.1))" }
        parts += ["sort_by=timestamp", "sort_order=desc", "offset=\(at)"]
        if c.nsfw { parts.append("include_nsfw=true") }
        API.shared.get(base + "/messages/search?" + parts.joined(separator: "&")) { [weak self] r in
            guard let self, self.token == t else { return }
            if r.status == 202 {
                self.heading.stringValue = "Discord is still indexing this…"
                DispatchQueue.main.asyncAfter(deadline: .now() + max(1, r.json["retry_after"].double ?? 2)) { if self.token == t { self.search(q, c) } }
                return
            }
            for j in r.json["threads"] { Store.shared.noteThread(j) }
            self.total = r.json["total_results"].int ?? 0
            let list = r.json["messages"].compactMap { group in group.first { $0["hit"].bool } ?? group.first { _ in true } }.map { Message($0, store: .shared) }
            self.heading.stringValue = "\(self.total.formatted()) results"
            self.present(list, empty: r.ok ? "Nothing found" : r.problem)
            self.foot.arrangedSubviews.forEach { $0.removeFromSuperview() }
            guard self.total > 25 else { return }
            let back = IconButton("chevron.left", "Newer results", size: 12) { [weak self] in self?.page(-25, q, c) }
            let next = IconButton("chevron.right", "Older results", size: 12) { [weak self] in self?.page(25, q, c) }
            back.isEnabled = at > 0
            next.isEnabled = at + 25 < self.total
            let l = NSTextField(labelWithString: "\(at + 1)–\(min(at + 25, self.total))")
            l.font = Theme.font(-2)
            [back, l, next].forEach(self.foot.addArrangedSubview)
        }
    }

    private func page(_ d: Int, _ q: String, _ c: Channel) { offset = max(0, min(offset + d, total - 1)); token += 1; search(q, c) }

    // MARK: Threads

    private func loadThreads(_ c: Channel, more: Bool) {
        let parent = c.type.isThread ? Store.shared.channels[c.parentID] ?? c : c
        heading.stringValue = "Threads"
        if !more { threads = (Store.shared.guilds[parent.guildID]?.threads ?? []).filter { $0.parentID == parent.id }; offset = 0 }
        let t = token
        API.shared.get("/channels/\(parent.id)/threads/search", ["archived": "true", "sort_by": "last_message_time", "sort_order": "desc", "limit": "25", "offset": String(offset)]) { [weak self] r in
            guard let self, self.token == t else { return }
            for j in r.json["threads"] { Store.shared.noteThread(j); if let x = Store.shared.channels[j["id"].id], !self.threads.contains(where: { $0.id == x.id }) { self.threads.append(x) } }
            self.offset += 25
            self.rows = self.threads.map(Row.thread) + (r.json["has_more"].bool ? [.more] : [])
            if self.rows.isEmpty { self.rows = [.text(r.ok ? "No threads yet" : r.problem)] }
            self.table.reloadData()
        }
    }

    // MARK: Members

    private func reload() {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [self] in pending = false; if mode == .members { rebuild() } }
    }

    private func rebuild() {
        let s = Store.shared
        guard let c = Navigator.shared?.channel else {
            // Beside the friends list: who's doing something.
            heading.stringValue = Navigator.shared?.showsFriends ?? false ? "Active Now" : ""
            rows = s.relationships.filter { id, r in r == .friend && s.presences[id]?.activities.contains { $0.type != 4 } ?? false }.keys.sorted { (s.user($0)?.name ?? "") < (s.user($1)?.name ?? "") }.map(Row.activity)
            if rows.isEmpty, s.isReady { rows = [.text("It's quiet for now. When a friend starts playing or listening to something, it shows here.")] }
            table.reloadData()
            return
        }
        var out: [Row] = []
        if c.guildID == 0 {
            heading.stringValue = c.type == .dm ? "" : "\(c.recipients.count + 1) members"
            out = (c.recipients + [s.me.id]).map(Row.person)
        } else if let l = s.memberList(c), !l.groups.isEmpty {
            heading.stringValue = "\(l.total.formatted()) members · \(l.online.formatted()) online"
            let g = s.guilds[c.guildID]
            let count = l.groups.reduce(0) { $0 + $1.count + 1 }
            for i in 0..<count {
                switch l.items[safe: i] ?? nil {
                case .group(let id, let n)?:
                    let name = id == "online" ? "Online" : id == "offline" ? "Offline" : UInt64(id).flatMap { g?.role($0)?.name } ?? "Members"
                    out.append(.group(name, l.groups.first { $0.id == id }?.count ?? n))
                case .member(let id)?: out.append(.person(id))
                case nil: out.append(.loading)
                }
            }
        } else { heading.stringValue = "Members"; out = (0..<8).map { _ in .loading } }
        rows = out
        table.reloadData()
    }

    /// The gateway sends members in blocks of 100, for the blocks on screen.
    @objc private func scrolled() {
        guard mode == .members, isShown, let c = Navigator.shared?.channel, c.guildID != 0 else { return }
        let v = table.rows(in: table.visibleRect)
        guard v.length > 0 else { return }
        let a = v.location / 100, b = (v.location + v.length) / 100
        var blocks = [0]
        for k in a...b where k != 0 { blocks.append(k) }
        Store.shared.subscribe(c, ranges: blocks.prefix(3).map { [$0 * 100, $0 * 100 + 99] })
    }

    private func click(_ i: Int) {
        guard let r = rows[safe: i], let n = Navigator.shared else { return }
        switch r {
        case .person(let id), .activity(let id): if let u = Store.shared.user(id) { n.profile(u, from: table, rect: table.rect(ofRow: i), edge: .minX) }
        case .thread(let c): n.open(c)
        case .more: if let c = n.channel { loadThreads(c, more: true) }
        default: break
        }
    }

    func numberOfRows(in t: NSTableView) -> Int { rows.count }
    func tableView(_ t: NSTableView, heightOfRow r: Int) -> CGFloat { switch rows[r] { case .group: 30; case .thread: 50; case .activity: 118; case .text: 70; default: 44 } }
    func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case .person(let id):
            let v = t.makeView(withIdentifier: .init("person"), owner: nil) as? PersonCell ?? PersonCell("person")
            v.show(id, Navigator.shared?.channel)
            return v
        case .activity(let id):
            let v = t.makeView(withIdentifier: .init("activity"), owner: nil) as? ActivityCell ?? ActivityCell("activity")
            v.show(id)
            return v
        default:
            let v = t.makeView(withIdentifier: .init("text"), owner: nil) as? TextCell ?? TextCell("text")
            v.show(rows[row])
            return v
        }
    }

    // MARK: Results

    func list(_ list: MessageList, hit: Hit, in m: Message, view: NSView, rect: CGRect) {}
    func list(_ list: MessageList, text a: TextAction, in m: Message, view: NSView, rect: CGRect) { if case .link(let s) = a.kind { Navigator.shared?.open(link: s) } else { list.onOpen?(m) } }
    func list(_ list: MessageList, menuFor m: Message, hit: Hit?, text: TextAction?, selection: String) -> NSMenu {
        NSMenu.of([MenuItem("Go to Message", "arrow.right") { list.onOpen?(m) }, MenuItem("Copy Text", "text.quote") { Actions.copy(m.content) }, MenuItem("Copy Message Link", "link") { Actions.copy(Actions.link(m)) }])
    }
    func listNeedsOlder(_ list: MessageList) {}
    func listNeedsNewer(_ list: MessageList) {}
    func listScrolled(_ list: MessageList) {}
    func hoverActions(for m: Message) -> [(symbol: String, tip: String, run: (NSView) -> Void)] { [] }
}

final class PersonCell: HoverCell {
    private let avatar = AvatarView()
    private var name = "", detail = "", color: NSColor?, faded = false, owner = false, bot = false

    override init(_ id: String) { super.init(id); addSubview(avatar) }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ id: Snowflake, _ c: Channel?) {
        let s = Store.shared
        guard let u = s.user(id) else { return }
        let g = s.guilds[c?.guildID ?? 0]
        let st = s.status(of: id)
        avatar.show(u, guild: g?.id ?? 0, status: st)
        name = s.name(u, in: g?.id ?? 0)
        detail = s.presences[id]?.summary ?? ""
        color = g.flatMap { Theme.readable($0.color(of: id), dark: isDark) }
        faded = st == .offline || st == .invisible
        owner = g?.ownerID == id || (c?.type == .group && c?.ownerID == id)
        bot = u.isBot
        alphaValue = faded ? 0.5 : 1
        setAccessibilityLabel("\(name), \(st.label)")
        needsDisplay = true
    }
    override func layout() { super.layout(); avatar.frame = CGRect(x: 14, y: 6, width: 32, height: 32) }
    override func draw(_ d: NSRect) {
        background(selected: false, CGRect(x: 7, y: 1, width: bounds.width - 14, height: bounds.height - 2))
        let f = Theme.font(-0.5, .medium), h = ceil(f.boundingRectForFont.height), y = detail.isEmpty ? (bounds.height - h) / 2 + 1 : 5
        let room = bounds.width - 56 - 40
        name.draw(in: CGRect(x: 56, y: y, width: room, height: h), f, color ?? Theme.text)
        var x = 56 + min(room, name.size(f).width) + 5
        if owner { Theme.draw(symbol: "crown.fill", in: CGRect(x: x, y: y, width: 14, height: h), size: 9, color: .systemYellow); x += 18 }
        if bot { "APP".draw(in: CGRect(x: x, y: y + 3, width: 30, height: 12), .systemFont(ofSize: 9, weight: .bold), Theme.tertiary) }
        if !detail.isEmpty { detail.draw(in: CGRect(x: 56, y: 23, width: bounds.width - 70, height: 15), Theme.font(-3), Theme.secondary) }
    }
}

/// A friend and what they're playing, listening to or watching.
final class ActivityCell: HoverCell {
    private let avatar = AvatarView()
    private let art = ImageLayer()
    private var name = "", what = "", title = "", detail = "", symbol = ""

    override init(_ id: String) { super.init(id); addSubview(avatar); layer!.addSublayer(art); art.cornerRadius = 7; art.contentsGravity = .resizeAspectFill }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ id: Snowflake) {
        let s = Store.shared
        guard let u = s.user(id), let a = s.presences[id]?.activities.first(where: { $0.type != 4 }) else { return }
        avatar.show(u, status: s.status(of: id))
        name = s.name(u, in: 0)
        let t = a.start.map { -$0.timeIntervalSinceNow } ?? 0
        let ago = t >= 86400 ? "\(Int(t / 86400))d" : t >= 3600 ? "\(Int(t / 3600))h" : t >= 60 ? "\(Int(t / 60))m" : ""
        what = a.type == 0 ? a.name + (ago.isEmpty ? "" : " – " + ago) : a.summary
        title = a.details ?? a.name
        detail = a.state ?? ["Playing", "Streaming", "Listening", "Watching"][safe: Int(a.type)] ?? ""
        symbol = ["gamecontroller.fill", "dot.radiowaves.left.and.right", "music.note", "play.tv.fill"][safe: Int(a.type)] ?? "sparkles"
        art.show(a.art, pixels: 96)
        art.isHidden = a.art == nil
        setAccessibilityLabel("\(name), \(what)")
        needsLayout = true
        needsDisplay = true
    }

    override func layout() { super.layout(); avatar.frame = CGRect(x: 20, y: 14, width: 32, height: 32); art.frame = CGRect(x: 20, y: 66, width: 34, height: 34) }

    override func draw(_ d: NSRect) {
        let card = NSBezierPath(roundedRect: CGRect(x: 10.5, y: 4.5, width: bounds.width - 21, height: 107), xRadius: 8, yRadius: 8)
        Theme.raised.setFill()
        card.fill()
        Theme.line.setStroke()
        card.stroke()
        NSGraphicsContext.saveGraphicsState()
        card.addClip()
        (hovering ? Theme.fill : Theme.hover).setFill()
        CGRect(x: 10, y: 4, width: bounds.width - 20, height: 53).fill(using: .sourceOver)
        NSGraphicsContext.restoreGraphicsState()
        let w = bounds.width - 64 - 20
        name.draw(in: CGRect(x: 62, y: 13, width: w - 24, height: 18), Theme.font(-0.5, .semibold), Theme.text)
        what.draw(in: CGRect(x: 62, y: 31, width: w - 24, height: 16), Theme.font(-2.5), Theme.secondary)
        Theme.draw(symbol: symbol, in: CGRect(x: bounds.width - 42, y: 20, width: 20, height: 20), size: 13, color: .systemGreen)
        if art.isHidden { Theme.fill.setFill(); NSBezierPath(roundedRect: CGRect(x: 20, y: 66, width: 34, height: 34), xRadius: 7, yRadius: 7).fill(); Theme.draw(symbol: symbol, in: CGRect(x: 20, y: 66, width: 34, height: 34), size: 14, color: Theme.secondary) }
        title.draw(in: CGRect(x: 62, y: 66, width: w, height: 18), Theme.font(-1, .medium), Theme.text)
        detail.draw(in: CGRect(x: 62, y: 84, width: w, height: 16), Theme.font(-2.5), Theme.secondary)
    }
}

final class TextCell: HoverCell {
    private var row = InspectorController.Row.loading
    func show(_ r: InspectorController.Row) { row = r; needsDisplay = true; if case .thread(let c) = r { setAccessibilityLabel(c.name) } }
    override func draw(_ d: NSRect) {
        let s = Store.shared
        switch row {
        case .group(let n, let k): "\(n) — \(k)".draw(in: CGRect(x: 14, y: 11, width: bounds.width - 28, height: 16), Theme.font(-2.5, .semibold), Theme.secondary)
        case .loading:
            Theme.fill.setFill()
            NSBezierPath(ovalIn: CGRect(x: 14, y: 6, width: 32, height: 32)).fill()
            NSBezierPath(roundedRect: CGRect(x: 56, y: 17, width: 96, height: 10), xRadius: 5, yRadius: 5).fill()
        case .text(let t): t.draw(in: CGRect(x: 14, y: 8, width: bounds.width - 28, height: 60), Theme.font(-1), Theme.secondary, truncate: .byWordWrapping)
        case .more: "Show more".draw(in: CGRect(x: 14, y: 12, width: bounds.width - 28, height: 18), Theme.font(-1, .medium), .controlAccentColor)
        case .thread(let c):
            background(selected: c.id == s.openChannel, CGRect(x: 7, y: 1, width: bounds.width - 14, height: bounds.height - 2))
            c.name.draw(in: CGRect(x: 14, y: 7, width: bounds.width - 28, height: 18), Theme.font(-0.5, s.isUnread(c) ? .semibold : .medium), Theme.text)
            let info = "\(c.thread?.messageCount ?? 0) messages · " + Theme.ago(max(c.lastMessageID, c.id).date) + (c.thread?.archived ?? false ? " · closed" : "")
            info.draw(in: CGRect(x: 14, y: 26, width: bounds.width - 28, height: 15), Theme.font(-3), Theme.secondary)
        case .person, .activity: break
        }
    }
}
