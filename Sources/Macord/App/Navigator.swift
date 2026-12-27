import AppKit

/// The main window, and every way of getting somewhere in it.
final class Navigator: NSObject, NSWindowDelegate, NSSearchFieldDelegate {
    static private(set) var shared: Navigator?

    let window: NSWindow
    let chat = ChatController()
    private let sidebar = SidebarController()
    private let inspector = InspectorController()
    private let split = NSSplitViewController(), inner = NSSplitViewController()
    private let content = NSViewController()
    private var header: HeaderBar!
    private var strip: TitleStrip!
    private var channelsItem: NSSplitViewItem!
    private var friends: FriendsController?
    private var forum: ForumController?
    private var membersItem: NSSplitViewItem!
    private weak var shown: NSViewController?

    /// The server on screen, or 0 for direct messages.
    private(set) var guild: Snowflake = 0
    private(set) var channel: Channel?
    private(set) var showsFriends = false
    private(set) var recent: [Snowflake] = []
    private var history: [Snowflake] = [], position = -1
    private var lastChannel: [Snowflake: Snowflake] = [:]

    static func start() { if shared == nil { shared = Navigator() } }
    static func end() { shared?.window.delegate = nil; shared?.window.close(); shared = nil }

    private override init() {
        window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1180, height: 760), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
        super.init()
        for (k, v) in UserDefaults.standard.dictionary(forKey: "lastChannels") as? [String: String] ?? [:] { if let a = UInt64(k), let b = UInt64(v) { lastChannel[a] = b } }

        header = HeaderBar(self)
        strip = TitleStrip { [weak self] in self?.toggle(.inbox) }
        content.view = Panel(Theme.chat)
        let middle = NSSplitViewItem(viewController: content)
        middle.minimumThickness = 300
        membersItem = NSSplitViewItem(viewController: inspector)
        membersItem.minimumThickness = 190
        membersItem.maximumThickness = 420
        membersItem.canCollapse = true
        membersItem.holdingPriority = .init(260)
        membersItem.isCollapsed = UserDefaults.standard.bool(forKey: "hideMembers")
        [middle, membersItem].forEach(inner.addSplitViewItem)
        inner.splitView.dividerStyle = .thin
        inner.splitView.autosaveName = "conversation"

        // The bar runs over the conversation and the member list alike.
        let right = NSViewController()
        right.view = Navigator.stacked(header, HeaderBar.height, inner.view)
        right.addChild(inner)
        channelsItem = NSSplitViewItem(viewController: sidebar)
        channelsItem.minimumThickness = 220
        channelsItem.maximumThickness = 400
        channelsItem.canCollapse = true
        channelsItem.holdingPriority = .init(260)
        [channelsItem, NSSplitViewItem(viewController: right)].forEach(split.addSplitViewItem)
        split.splitView.dividerStyle = .thin
        split.splitView.autosaveName = "window"

        let root = NSViewController()
        root.view = Navigator.stacked(strip, TitleStrip.height, split.view)
        root.addChild(split)
        window.contentViewController = root
        window.setContentSize(CGSize(width: 1180, height: 760))
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = Theme.base
        window.minSize = CGSize(width: 720, height: 420)
        window.title = "Macord"
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.delegate = self
        window.center()
        window.setFrameAutosaveName("main")

        let s = Store.shared
        s.observe(self) { [weak self] in self?.changed($0) }
        s.isReading = { [weak self] in self?.chat.isReading ?? false }
        Voice.shared.observe(self) { [weak self] in self?.voiceChanged() }
        Voice.shared.observeSpeaking(self) { [weak self] in self?.sidebar.channels.speakingChanged() }
        Navigator.shared = self
        window.makeKeyAndOrderFront(nil)
        if s.isReady { restore() } else { sidebar.channels.reload() }
    }

    private static func stacked(_ top: NSView, _ h: CGFloat, _ rest: NSView) -> NSView {
        let v = NSView()
        for x in [top, rest] { x.translatesAutoresizingMaskIntoConstraints = false; v.addSubview(x) }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: v.topAnchor), top.heightAnchor.constraint(equalToConstant: h), top.leadingAnchor.constraint(equalTo: v.leadingAnchor), top.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            rest.topAnchor.constraint(equalTo: top.bottomAnchor), rest.bottomAnchor.constraint(equalTo: v.bottomAnchor), rest.leadingAnchor.constraint(equalTo: v.leadingAnchor), rest.trailingAnchor.constraint(equalTo: v.trailingAnchor),
        ])
        return v
    }

    var inspectorVisible: Bool { !membersItem.isCollapsed && window.isVisible }

    private func changed(_ c: Change) {
        switch c {
        case .ready: if channel == nil && !showsFriends { restore() } else { subscribe() }
        case .guilds:
            if guild != 0, Store.shared.guilds[guild] == nil { openHome() }
        case .guild(let g): if g == guild, channel == nil { open(guild: g) } else if let c = channel, c.guildID == g, Store.shared.channels[c.id] == nil { channel = nil; open(guild: g) }
        case .channel(let id): if id == channel?.id { if Store.shared.channels[id] == nil { channel = nil; guild == 0 ? openFriends() : open(guild: guild) } else { titles() } }
        case .privateChannels: if let c = channel, c.guildID == 0, Store.shared.channels[c.id] == nil { openFriends() }
        case .connection, .me: titles()
        case .unread: Notifier.updateBadge()
        case .relationships: titles(); Notifier.updateBadge()
        default: break
        }
        if case .ready = c { Notifier.updateBadge() }
    }

    private func voiceChanged() {
        sidebar.channels.reload()
        sidebar.rail.selectionChanged()
        chat.voiceChanged()
        updateBar()
    }

    private func restore() {
        let s = Store.shared
        let id = UInt64(UserDefaults.standard.string(forKey: "openChannel") ?? "") ?? 0
        if let c = s.channels[id], s.isVisible(c) { open(c) } else { openFriends() }
    }

    // MARK: Going places

    private func swap(_ v: NSViewController) {
        guard shown !== v else { return }
        if let old = shown { old.view.removeFromSuperview(); old.removeFromParent() }
        content.addChild(v)
        v.view.frame = content.view.bounds
        v.view.autoresizingMask = [.width, .height]
        content.view.addSubview(v.view)
        shown = v
        if v !== friends { friends = nil }
        if v !== forum { forum = nil }
    }

    func open(_ c: Channel) { open(c, at: 0) }

    private func open(_ c: Channel, at message: Snowflake, record: Bool = true) {
        let s = Store.shared
        guard s.channels[c.id] != nil, c.type != .category else { return }
        guard s.isVisible(c) else { Alert.show("You can't see this channel", "It's private, or your roles don't allow it."); return }
        let changedGuild = guild != c.guildID || showsFriends
        guild = c.guildID
        channel = c
        showsFriends = false
        s.openChannel = c.id
        lastChannel[guild] = c.id
        recent = [c.id] + recent.filter { $0 != c.id }.prefix(11)
        if record, history[safe: position] != c.id { history = Array(history.prefix(position + 1).suffix(40)) + [c.id]; position = history.count - 1 }
        UserDefaults.standard.set(String(c.id), forKey: "openChannel")
        if c.type.isForum {
            if forum == nil { forum = ForumController() }
            chat.open(nil)
            swap(forum!)
            forum!.open(c)
        } else {
            swap(chat)
            chat.open(c, at: message)
        }
        if changedGuild { header.search.stringValue = ""; if case .search = inspector.mode { inspector.show(.members) } }
        if changedGuild { sidebar.channels.reload(scrollToTop: true) }
        sidebar.channels.selectionChanged()
        sidebar.rail.selectionChanged()
        subscribe()
        titles()
        fitInspector()
        inspector.channelChanged()
    }

    private func subscribe() { Store.shared.subscribe(channel) }

    func open(guild id: Snowflake) {
        let s = Store.shared
        guard let g = s.guilds[id] else { return }
        if let c = lastChannel[id].flatMap({ s.channels[$0] }), s.isVisible(c) { open(c); return }
        if let c = s.sidebar(g).flatMap(\.channels).first(where: { !$0.type.isVoice && !$0.type.isForum }) ?? s.sidebar(g).flatMap(\.channels).first { open(c) } else {
            guild = id; channel = nil; showsFriends = false; s.openChannel = 0
            chat.open(nil)
            sidebar.channels.reload(scrollToTop: true)
            sidebar.rail.selectionChanged()
            titles()
        }
    }

    func openHome() { if let c = lastChannel[0].flatMap({ Store.shared.channels[$0] }) { open(c) } else { openFriends() } }

    func openFriends(requests: Bool = false) {
        guild = 0
        channel = nil
        showsFriends = true
        Store.shared.openChannel = 0
        chat.open(nil)
        if friends == nil { friends = FriendsController() }
        swap(friends!)
        if requests { friends!.showRequests() }
        sidebar.channels.reload(scrollToTop: true)
        sidebar.rail.selectionChanged()
        titles()
        fitInspector()
        inspector.channelChanged()
    }

    /// The right-hand side has nothing to say about a one-to-one conversation.
    private func fitInspector() {
        let hide = UserDefaults.standard.bool(forKey: "hideMembers") || (channel?.type == .dm && inspector.mode == .members)
        if membersItem.isCollapsed != hide { membersItem.isCollapsed = hide }
    }

    func jump(guild g: Snowflake, channel id: Snowflake, message: Snowflake) {
        let s = Store.shared
        if let c = s.channels[id] { open(c, at: message); return }
        // A thread we haven't heard of yet.
        API.shared.get("/channels/\(id)") { [weak self] r in
            guard r.ok else { Alert.show("Couldn't open that", r.problem); return }
            s.noteThread(r.json)
            if let c = s.channels[id] { self?.open(c, at: message) }
        }
    }

    func open(link: String) {
        if link.contains("discord.gg/") || link.contains("discord.com/invite/"), let c = Actions.inviteCode(link) { Actions.join(c); return }
        switch TextAction.link(link).kind {
        case .message(let g, let c, let m): jump(guild: g, channel: c, message: m)
        case .channel(let c): if let x = Store.shared.channels[c] { open(x) } else { jump(guild: 0, channel: c, message: 0) }
        default:
            // Only web and mail links: a message must not be able to launch other things.
            if let u = URL(string: link), ["http", "https", "mailto"].contains(u.scheme?.lowercased()) { NSWorkspace.shared.open(u) }
        }
    }

    func profile(_ u: User, from v: NSView?, rect: CGRect? = nil, edge: NSRectEdge = .maxX) {
        let p = ProfileController.popover(u, guild: Store.shared.guilds[guild])
        if let v, v.window != nil { p.show(relativeTo: rect ?? v.bounds, of: v, preferredEdge: edge) } else { let b = content.view.bounds; p.show(relativeTo: CGRect(x: b.midX, y: b.midY, width: 1, height: 1), of: content.view, preferredEdge: .maxY) }
    }

    @objc func back(_ s: Any?) { travel(-1) }
    @objc func forward(_ s: Any?) { travel(1) }
    private func travel(_ d: Int) {
        var p = position + d
        while history.indices.contains(p) { if let c = Store.shared.channels[history[p]] { position = p; open(c, at: 0, record: false); return }; p += d }
    }

    /// Moves through the channels in the sidebar.
    func step(_ d: Int, unread: Bool) {
        let s = Store.shared
        let list = s.guilds[guild].map { s.sidebar($0).flatMap(\.channels).filter { !$0.type.isVoice } } ?? s.privateChannels
        guard !list.isEmpty else { return }
        var i = list.firstIndex { $0.id == channel?.id } ?? 0
        for _ in list { i = (i + d + list.count) % list.count; if !unread || (s.isUnread(list[i]) && !s.isMuted(list[i])) || s.mentions(list[i]) > 0 { open(list[i]); return } }
    }

    func openServer(_ n: Int) { if n == 0 { openHome(); return }; let l = Store.shared.folders.flatMap(\.guilds); if n <= l.count { open(guild: l[n - 1]) } }

    // MARK: Inspector

    func inspect(_ m: InspectorController.Mode) {
        if membersItem.isCollapsed { membersItem.animator().isCollapsed = false; UserDefaults.standard.set(false, forKey: "hideMembers") }
        inspector.show(m)
        updateBar()
    }

    /// The buttons open their list, and a second click brings the members back.
    func toggle(_ m: InspectorController.Mode) { inspect(!membersItem.isCollapsed && inspector.mode == m ? .members : m); fitInspector(); updateBar() }

    func toggleChannels() { channelsItem.animator().isCollapsed.toggle() }

    @objc func toggleMembers(_ s: Any?) {
        if !membersItem.isCollapsed, inspector.mode != .members { inspector.show(.members); fitInspector(); updateBar(); return }
        let hide = !membersItem.isCollapsed
        membersItem.animator().isCollapsed = hide
        UserDefaults.standard.set(hide, forKey: "hideMembers")
        if !hide { inspector.show(.members) }
        updateBar(membersShown: !hide)
    }
    @objc func showPins(_ s: Any?) { inspect(.pins) }
    @objc func showThreads(_ s: Any?) { inspect(.threads) }
    @objc func showInbox(_ s: Any?) { inspect(.inbox) }
    @objc func startCall(_ s: Any?) { if let c = channel { if Voice.shared.channel?.id == c.id { Voice.shared.leave() } else { Voice.shared.join(c, ring: c.type.isPrivate) } } }
    @objc func find(_ s: Any?) { window.makeFirstResponder(header.search) }
    @objc func searched(_ f: NSSearchField) { let q = f.stringValue.trimmingCharacters(in: .whitespaces); if q.isEmpty { if case .search = inspector.mode { inspector.show(.members) } } else { inspect(.search(q)) } }

    // MARK: Window

    private func titles() {
        let s = Store.shared
        if let c = channel {
            window.title = (c.type.isPrivate || c.type.isVoice ? "" : c.type.isThread ? "" : "#") + s.title(c)
            window.subtitle = s.connection == .connected ? c.type == .dm ? c.recipients.first.flatMap(s.user)?.tag ?? "" : c.topic.map { Markdown.plain($0, s, guild: c.guildID) } ?? (c.type.isThread ? s.channels[c.parentID].map { "#" + $0.name } ?? "" : "") : "Reconnecting…"
        } else {
            window.title = showsFriends ? "Friends" : s.guilds[guild]?.name ?? "Macord"
            window.subtitle = s.connection == .connected || !s.isReady ? "" : "Reconnecting…"
        }
        updateBar()
    }

    func windowDidBecomeKey(_ n: Notification) { chat.acknowledge() }
    func windowWillClose(_ n: Notification) {
        UserDefaults.standard.set(Dictionary(uniqueKeysWithValues: lastChannel.map { (String($0.key), String($0.value)) }), forKey: "lastChannels")
        chat.unload()
        releaseMemory()
    }
    func show() {
        if !window.isVisible { chat.reload() }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    /// Gives back whatever can be loaded again. Runs when the app goes to the background.
    func releaseMemory() {
        chat.list.releaseMemory()
        inspector.releaseMemory()
        if let c = channel, chat.list.isAtBottom { Store.shared.shrinkLog(c.id) }
        Store.shared.prune()
        ImageLoader.shared.purge()
        DispatchQueue.main.async { Memory.trim() }
    }

    // MARK: The bars on top

    /// Shows only the buttons that mean something for what's open.
    private func updateBar(membersShown: Bool? = nil) {
        let s = Store.shared, c = channel, shown = membersShown ?? !membersItem.isCollapsed
        let calling = Voice.shared.channel != nil && Voice.shared.channel?.id == c?.id
        header.call.title = calling ? "Hang Up" : "Call"
        header.call.symbol = calling ? "phone.down.fill" : "phone.fill"
        header.call.toolTip = calling ? "Leave the call" : "Start or join a call here"
        header.call.isHidden = !(c?.type.isPrivate ?? false)
        header.threads.isHidden = !(c.map { $0.guildID != 0 && [.text, .news].contains($0.type) } ?? false)
        header.pins.isHidden = c == nil || c!.type.isForum
        header.members.isHidden = c?.type == .dm
        header.members.title = showsFriends ? "Active Now" : "Members"
        header.members.toolTip = showsFriends ? "Show or hide what your friends are doing (⌥⌘M)" : "Show or hide the member list (⌥⌘M)"
        header.search.isHidden = c == nil
        header.threads.isOn = shown && inspector.mode == .threads
        header.pins.isOn = shown && inspector.mode == .pins
        header.members.isOn = shown && inspector.mode == .members
        strip.inbox.isOn = shown && inspector.mode == .inbox
        strip.inbox.isHidden = !s.isReady
        header.accessory = showsFriends ? friends?.bar : nil
        let symbol = c.map { $0.type.isPrivate ? $0.type == .dm || $0.type == .group ? nil : "person.2" : ChannelIcon.symbol($0) } ?? (showsFriends ? "person.2.fill" : nil)
        header.show(title: c.map(s.title) ?? (showsFriends ? "Friends" : window.title), topic: c == nil ? "" : window.subtitle, symbol: symbol, person: c?.type.isPrivate ?? false ? c : nil)
        strip.text = s.isReady && s.connection != .connected ? "Reconnecting…" : guild == 0 ? showsFriends ? "Friends" : "Direct Messages" : s.guilds[guild]?.name ?? ""
    }
}
