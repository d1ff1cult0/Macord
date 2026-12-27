import AppKit

final class FriendsController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private let tabs = NSSegmentedControl(labels: ["Online", "All", "Pending", "Blocked", "Requests"], trackingMode: .selectOne, target: nil, action: nil)
    private let search = NSSearchField()
    private let table = ListTable()
    private let count = NSTextField(labelWithString: "")
    private let empty = NSTextField(labelWithString: "")
    private var rows: [Snowflake] = []
    private var tab: Int { tabs.selectedSegment }

    override func loadView() {
        view = NSView()
        tabs.selectedSegment = 0
        tabs.target = self
        tabs.action = #selector(reload)
        tabs.controlSize = .large
        let add = TextButton("Add Friend") { [weak self] in self?.add() }
        add.bezelColor = .controlAccentColor
        let top = NSStackView(views: [tabs, add, NSView()])
        top.spacing = 12
        search.placeholderString = "Search"
        search.controlSize = .large
        search.delegate = self
        count.font = Theme.font(-1, .medium)
        count.textColor = Theme.secondary
        table.dataSource = self
        table.delegate = self
        table.clicked = { [weak self] i in
            guard let self, let id = self.rows[safe: i] else { return }
            if self.tab == 4 { if let c = Store.shared.channels[id] { Navigator.shared?.open(c) } } else if Store.shared.relationships[id] == .friend { Actions.openDM(id) { Navigator.shared?.open($0) } }
        }
        table.menuFor = { [weak self] i in self?.rows[safe: i].flatMap(Store.shared.user).map { Menus.user($0, guild: 0, voice: nil) } }
        let scroll = table.scrolling()
        empty.textColor = Theme.secondary
        for v in [top, search, count, scroll, empty] { v.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(v) }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12), top.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20), top.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            search.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 12), search.leadingAnchor.constraint(equalTo: top.leadingAnchor), search.trailingAnchor.constraint(equalTo: top.trailingAnchor),
            count.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 14), count.leadingAnchor.constraint(equalTo: top.leadingAnchor),
            scroll.topAnchor.constraint(equalTo: count.bottomAnchor, constant: 8), scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8), scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8), scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            empty.centerXAnchor.constraint(equalTo: view.centerXAnchor), empty.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
        Store.shared.observe(self) { [weak self] c in switch c { case .ready, .relationships, .privateChannels: self?.reload(); case .presence(let u): if self?.tab == 0, Store.shared.relationships[u] == .friend { self?.reload() }; default: break } }
        reload()
    }

    func showRequests() { tabs.selectedSegment = 4; reload() }
    func controlTextDidChange(_ n: Notification) { reload() }

    private func add() {
        Alert.ask("Add a friend", "Enter their username.", placeholder: "username", button: "Send Request") { n in
            guard !n.isEmpty else { return }
            Actions.addFriend(n) { r in Alert.show(r.ok ? "Request sent" : "Couldn't send the request", r.ok ? "\(n) will see it in their app." : r.problem) }
        }
    }

    @objc func reload() {
        guard isViewLoaded else { return }
        let s = Store.shared
        let t = tab, q = search.stringValue.lowercased()
        func name(_ id: Snowflake) -> String { s.user(id).map { s.name($0, in: 0) } ?? "" }
        if t == 4 { rows = s.privateChannels.filter { $0.isRequest || $0.spam }.map(\.id) } else {
            rows = s.relationships.filter { id, r in
                switch t {
                case 0: r == .friend && s.status(of: id) != .offline
                case 1: r == .friend
                case 2: r == .incoming || r == .outgoing
                default: r == .blocked
                }
            }.keys.filter { q.isEmpty || name($0).lowercased().contains(q) || s.user($0)?.username.contains(q) ?? false }.sorted { a, b in
                if t == 2, s.relationships[a] != s.relationships[b] { return s.relationships[a] == .incoming }
                return name(a).localizedCaseInsensitiveCompare(name(b)) == .orderedAscending
            }
        }
        let pending = s.relationships.values.filter { $0 == .incoming }.count
        tabs.setLabel(pending > 0 ? "Pending (\(pending))" : "Pending", forSegment: 2)
        count.stringValue = "\(["Online", "All friends", "Pending", "Blocked", "Message requests"][t]) – \(rows.count)"
        empty.stringValue = rows.isEmpty ? (q.isEmpty ? ["Nobody is online right now", "No friends here yet", "No pending requests", "You haven't blocked anyone", "No message requests"][t] : "Nobody by that name") : ""
        table.reloadData()
    }

    func numberOfRows(in t: NSTableView) -> Int { rows.count }
    func tableView(_ t: NSTableView, heightOfRow r: Int) -> CGFloat { 58 }
    func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row: Int) -> NSView? {
        let v = t.makeView(withIdentifier: .init("friend"), owner: nil) as? FriendCell ?? FriendCell("friend")
        if tab == 4 { v.show(request: rows[row]) } else { v.show(rows[row]) }
        return v
    }
}

private final class FriendCell: HoverCell {
    private let avatar = AvatarView()
    private let buttons = NSStackView()
    private var name = "", detail = "", badge: String?, playing = false
    override init(_ id: String) { super.init(id); addSubview(avatar); addSubview(buttons); buttons.spacing = 6 }
    required init?(coder: NSCoder) { fatalError() }

    private func add(_ i: String, _ t: String, _ f: @escaping () -> Void) {
        let b = IconButton(i, t, size: 15, f)
        b.widthAnchor.constraint(equalToConstant: 36).isActive = true
        b.heightAnchor.constraint(equalToConstant: 36).isActive = true
        buttons.addArrangedSubview(b)
    }

    func show(request id: Snowflake) {
        let s = Store.shared
        guard let c = s.channels[id] else { return }
        avatar.show(c)
        name = s.title(c)
        detail = "Wants to message you"
        badge = nil
        playing = false
        buttons.arrangedSubviews.forEach { $0.removeFromSuperview() }
        add("checkmark", "Accept") { API.shared.put("/channels/\(id)/recipients/@me", ["consent_status": 2]) { if $0.ok { c.isRequest = false; c.spam = false; s.emit(.privateChannels); Navigator.shared?.open(c) } else { Alert.show("Couldn't accept", $0.problem) } } }
        add("xmark", "Ignore") { API.shared.delete("/channels/\(id)/recipients/@me") { if !$0.ok { Alert.show("That didn't work", $0.problem) } } }
        needsLayout = true
        needsDisplay = true
    }

    func show(_ id: Snowflake) {
        let s = Store.shared
        guard let u = s.user(id) else { return }
        let r = s.relationships[id] ?? .none
        avatar.show(u, status: r == .friend ? s.status(of: id) : nil)
        name = s.name(u, in: 0)
        badge = u.badge
        let p = s.presences[id]
        detail = r == .incoming ? "Wants to be friends · \(u.tag)" : r == .outgoing ? "Request sent · \(u.tag)" : r == .blocked ? "Blocked · \(u.tag)" : p?.summary ?? s.status(of: id).label
        playing = r == .friend && p?.custom?.state == nil && p?.activities.contains { $0.type != 4 } ?? false
        buttons.arrangedSubviews.forEach { $0.removeFromSuperview() }
        switch r {
        case .friend: add("bubble.left.fill", "Message") { Actions.openDM(id) { Navigator.shared?.open($0) } }
        case .incoming: add("checkmark", "Accept") { Actions.befriend(id) }; add("xmark", "Ignore") { Actions.unfriend(id) }
        case .outgoing: add("xmark", "Cancel request") { Actions.unfriend(id) }
        case .blocked: add("hand.raised.slash", "Unblock") { Actions.unfriend(id) }
        default: break
        }
        add("ellipsis", "More") { [weak self] in if let v = self?.buttons.arrangedSubviews.last { Menus.user(u, guild: 0, voice: nil).popUp(positioning: nil, at: CGPoint(x: 0, y: 36), in: v) } }
        setAccessibilityLabel("\(name), \(detail)")
        needsLayout = true
        needsDisplay = true
    }
    override func layout() {
        super.layout()
        avatar.frame = CGRect(x: 12, y: 12, width: 34, height: 34)
        let w = CGFloat(buttons.arrangedSubviews.count) * 42 - 6
        buttons.frame = CGRect(x: bounds.width - w - 12, y: 11, width: w, height: 36)
    }
    override func draw(_ d: NSRect) {
        NSColor.separatorColor.setFill()
        CGRect(x: 12, y: 0, width: bounds.width - 24, height: 1).fill()
        background(selected: false, bounds.insetBy(dx: 4, dy: 2), radius: 10)
        let right = bounds.width - 160, f = Theme.font(0, .semibold)
        name.draw(in: CGRect(x: 58, y: 11, width: right, height: 19), f, Theme.text)
        if let badge { TagChip.draw(badge, x: 58 + ceil(name.size(f).width) + 7, midY: 20) }
        var x: CGFloat = 58
        if playing { Theme.draw(symbol: "gamecontroller.fill", in: CGRect(x: x, y: 31, width: 16, height: 15), size: 10, color: .systemGreen); x += 20 }
        detail.draw(in: CGRect(x: x, y: 30, width: right, height: 17), Theme.font(-1.5), Theme.secondary)
    }
}

/// The posts of a forum or media channel.
final class ForumController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private let table = ListTable()
    private let tags = NSPopUpButton()
    private let sort = NSPopUpButton()
    private let status = NSTextField(labelWithString: "")
    private var channel: Channel?
    private var posts: [Channel] = []
    private var first: [Snowflake: (author: String, text: String, picture: String?)] = [:]
    private var hasMore = false, loading = false, offset = 0, token = 0

    override func loadView() {
        view = NSView()
        let new = TextButton("New Post", prominent: false) { [weak self] in if let c = self?.channel { PostEditor(c).present(in: nil) } }
        sort.addItems(withTitles: ["Recently active", "Newest"])
        for p in [tags, sort] { p.target = self; p.action = #selector(changed) }
        let top = NSStackView(views: [sort, tags, status, NSView(), new])
        status.textColor = Theme.secondary
        table.dataSource = self
        table.delegate = self
        table.clicked = { [weak self] i in if let p = self?.posts[safe: i] { Navigator.shared?.open(p) } }
        table.menuFor = { [weak self] i in self?.posts[safe: i].map(Menus.channel) }
        let scroll = table.scrolling()
        for v in [top, scroll] { v.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(v) }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12), top.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20), top.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            scroll.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 10), scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8), scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8), scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    }

    func open(_ c: Channel) {
        channel = c
        tags.removeAllItems()
        tags.addItem(withTitle: "All tags")
        tags.addItems(withTitles: c.tags.map { ($0.emoji.map { $0.id == 0 ? $0.name + " " : "" } ?? "") + $0.name })
        tags.isHidden = c.tags.isEmpty
        changed()
    }

    @objc private func changed() { posts = []; first = [:]; offset = 0; token += 1; loading = false; table.reloadData(); load() }

    private func load() {
        guard let c = channel, !loading else { return }
        loading = true
        status.stringValue = "Loading…"
        let t = token
        var q = ["sort_by": sort.indexOfSelectedItem == 0 ? "last_message_time" : "creation_time", "sort_order": "desc", "limit": "25", "offset": String(offset)]
        if tags.indexOfSelectedItem > 0, let tag = c.tags[safe: tags.indexOfSelectedItem - 1] { q["tag"] = String(tag.id); q["tag_setting"] = "match_some" }
        API.shared.get("/channels/\(c.id)/threads/search", q) { [weak self] r in
            guard let self, self.token == t else { return }
            self.loading = false
            self.status.stringValue = r.ok ? "" : r.problem
            let s = Store.shared
            for j in r.json["threads"] { s.noteThread(j); if let p = s.channels[j["id"].id] { self.posts.append(p) } }
            for j in r.json["first_messages"] {
                let m = Message(j, store: s)
                let a = m.attachments.first { $0.isImage }
                self.first[m.channelID] = (s.name(m.author, in: c.guildID), RowBuilder.preview(m, s, guild: c.guildID), a.map { CDN.resized($0.proxyURL, 160, 160 * max(1, $0.height) / max(1, $0.width)) })
            }
            self.offset += 25
            self.hasMore = r.json["has_more"].bool
            if self.posts.isEmpty, r.ok { self.status.stringValue = "No posts yet" }
            self.table.reloadData()
        }
    }

    @objc private func scrolled() { if hasMore, !loading, table.visibleRect.maxY > table.bounds.height - 300 { load() } }

    func numberOfRows(in t: NSTableView) -> Int { posts.count }
    func tableView(_ t: NSTableView, heightOfRow r: Int) -> CGFloat { 84 }
    func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row: Int) -> NSView? {
        let v = t.makeView(withIdentifier: .init("post"), owner: nil) as? PostCell ?? PostCell("post")
        let p = posts[row], f = first[p.id]
        let names = p.thread?.tags.compactMap { id in channel?.tags.first { $0.id == id }?.name } ?? []
        v.show(p, author: f?.author ?? Store.shared.user(p.ownerID)?.name ?? "", text: f?.text ?? "", picture: f?.picture, tags: names)
        return v
    }
}

private final class PostCell: HoverCell {
    private let picture = ImageLayer()
    private var post: Channel?, author = "", text = "", tags: [String] = []
    override init(_ id: String) { super.init(id); layer!.addSublayer(picture); picture.cornerRadius = 10; picture.contentsGravity = .resizeAspectFill }
    required init?(coder: NSCoder) { fatalError() }
    func show(_ p: Channel, author: String, text: String, picture url: String?, tags: [String]) {
        post = p; self.author = author; self.text = text; self.tags = tags
        picture.show(url, pixels: 160)
        picture.isHidden = url == nil
        setAccessibilityLabel(p.name)
        needsDisplay = true
    }
    override func layout() { super.layout(); picture.frame = CGRect(x: bounds.width - 80, y: 11, width: 62, height: 62) }
    override func draw(_ d: NSRect) {
        guard let p = post else { return }
        background(selected: false, bounds.insetBy(dx: 6, dy: 2), radius: 12)
        if !hovering { Theme.hover.setFill(); NSBezierPath(roundedRect: bounds.insetBy(dx: 6, dy: 2), xRadius: 12, yRadius: 12).fill() }
        let w = bounds.width - 40 - (picture.isHidden ? 0 : 70)
        p.name.draw(in: CGRect(x: 20, y: 11, width: w, height: 20), Theme.font(1, Store.shared.isUnread(p) ? .bold : .semibold), Theme.text)
        (author.isEmpty ? text : author + ": " + text).draw(in: CGRect(x: 20, y: 33, width: w, height: 18), Theme.font(-1), Theme.secondary)
        let info = ([tags.joined(separator: ", "), "\(p.thread?.messageCount ?? 0) replies", Theme.ago(max(p.lastMessageID, p.id).date)] + (p.thread?.archived ?? false ? ["closed"] : [])).filter { !$0.isEmpty }.joined(separator: " · ")
        info.draw(in: CGRect(x: 20, y: 54, width: w, height: 16), Theme.font(-2.5), Theme.tertiary)
    }
}

private final class PostEditor: SheetController {
    private let channel: Channel
    private var name: NSTextField!
    private let text = NSTextView(frame: CGRect(x: 0, y: 0, width: 390, height: 140))
    private var boxes: [NSButton] = []
    init(_ c: Channel) { channel = c; super.init("New post in \(c.name)", confirm: "Post") }
    required init?(coder: NSCoder) { fatalError() }
    override func build() {
        name = field("Title")
        add(name)
        text.font = Theme.font()
        text.isRichText = false
        text.autoresizingMask = .width
        let s = NSScrollView()
        s.documentView = text
        s.borderType = .bezelBorder
        s.hasVerticalScroller = true
        s.heightAnchor.constraint(equalToConstant: 140).isActive = true
        add(s)
        boxes = channel.tags.prefix(12).map { NSButton(checkboxWithTitle: $0.name, target: nil, action: nil) }
        for i in stride(from: 0, to: boxes.count, by: 4) { add(NSStackView(views: Array(boxes[i..<min(i + 4, boxes.count)])), fill: false) }
    }
    override func submit() {
        let n = name.stringValue.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, !text.string.isEmpty else { NSSound.beep(); return }
        let tags = zip(boxes, channel.tags).filter { $0.0.state == .on }.prefix(5).map { String($0.1.id) }
        API.shared.post("/channels/\(channel.id)/threads", ["name": n, "auto_archive_duration": 4320, "applied_tags": tags, "message": ["content": text.string]] as [String: Any]) { r in
            guard r.ok else { Alert.show("Couldn't post", r.problem); return }
            Store.shared.noteThread(r.json)
            if let c = Store.shared.channels[r.json["id"].id] { Navigator.shared?.open(c) }
        }
        close()
    }
}
