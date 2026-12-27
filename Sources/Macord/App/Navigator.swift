import AppKit

/// The main window, and every way of getting somewhere in it.
final class Navigator: NSObject, NSWindowDelegate, NSToolbarDelegate, NSSearchFieldDelegate, NSToolbarItemValidation {
    static private(set) var shared: Navigator?

    let window: NSWindow
    let chat = ChatController()
    private let sidebar = SidebarController()
    private let inspector = InspectorController()
    private let split = NSSplitViewController()
    private let content = NSViewController()
    private var friends: FriendsController?
    private var forum: ForumController?
    private var membersItem: NSSplitViewItem!
    private weak var shown: NSViewController?
    private var searchItem: NSSearchToolbarItem?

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

        content.view = NSView()
        let side = NSSplitViewItem(sidebarWithViewController: sidebar)
        side.minimumThickness = 250
        side.maximumThickness = 400
        side.canCollapse = true
        let middle = NSSplitViewItem(viewController: content)
        middle.minimumThickness = 380
        membersItem = NSSplitViewItem(inspectorWithViewController: inspector)
        membersItem.minimumThickness = 220
        membersItem.maximumThickness = 420
        membersItem.isCollapsed = UserDefaults.standard.bool(forKey: "hideMembers")
        [side, middle, membersItem].forEach(split.addSplitViewItem)
        split.splitView.autosaveName = "main"

        window.contentViewController = split
        window.setContentSize(CGSize(width: 1180, height: 760))
        window.minSize = CGSize(width: 680, height: 420)
        window.title = "Macord"
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.delegate = self
        let t = NSToolbar(identifier: "main")
        t.delegate = self
        t.displayMode = .iconOnly
        window.toolbar = t
        window.toolbarStyle = .unified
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
        updateToolbar()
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
        if changedGuild, case .search = inspector.mode { searchItem?.searchField.stringValue = ""; inspector.show(.members) }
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
    }

    @objc func toggleMembers(_ s: Any?) {
        if !membersItem.isCollapsed, inspector.mode != .members { inspector.show(.members); return }
        let hide = !membersItem.isCollapsed
        membersItem.animator().isCollapsed = hide
        UserDefaults.standard.set(hide, forKey: "hideMembers")
        if !hide { inspector.show(.members) }
    }
    @objc func showPins(_ s: Any?) { inspect(.pins) }
    @objc func showThreads(_ s: Any?) { inspect(.threads) }
    @objc func showInbox(_ s: Any?) { inspect(.inbox) }
    @objc func startCall(_ s: Any?) { if let c = channel { if Voice.shared.channel?.id == c.id { Voice.shared.leave() } else { Voice.shared.join(c, ring: c.type.isPrivate) } } }
    @objc func find(_ s: Any?) { searchItem?.beginSearchInteraction() }
    @objc private func searched(_ f: NSSearchField) { let q = f.stringValue.trimmingCharacters(in: .whitespaces); if q.isEmpty { if case .search = inspector.mode { inspector.show(.members) } } else { inspect(.search(q)) } }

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
        updateToolbar()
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

    // MARK: Toolbar

    private static let ids = ["back", "call", "threads", "pins", "inbox", "members", "search"].map { NSToolbarItem.Identifier($0) }
    func toolbarAllowedItemIdentifiers(_ t: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(t) }
    func toolbarDefaultItemIdentifiers(_ t: NSToolbar) -> [NSToolbarItem.Identifier] {
        let i = Navigator.ids
        return [.toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace, i[1], i[2], i[3], i[4], .space, i[6], .inspectorTrackingSeparator, .flexibleSpace, i[5]]
    }

    func toolbar(_ t: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar: Bool) -> NSToolbarItem? {
        if id.rawValue == "search" {
            let i = NSSearchToolbarItem(itemIdentifier: id)
            i.searchField.placeholderString = "Search"
            i.searchField.target = self
            i.searchField.action = #selector(searched)
            i.searchField.sendsWholeSearchString = true
            i.searchField.toolTip = "Search messages. Filters: from:name in:channel has:image mentions:name before:2025-01-31 after:2025-01-01"
            i.preferredWidthForSearchField = 180
            i.resignsFirstResponderWithCancel = true
            searchItem = i
            return i
        }
        let (symbol, tip, action): (String, String, Selector) = switch id.rawValue {
        case "call": ("phone", "Call", #selector(startCall))
        case "threads": ("bubble.left.and.bubble.right", "Threads", #selector(showThreads))
        case "pins": ("pin", "Pinned messages", #selector(showPins))
        case "inbox": ("tray", "Recent mentions", #selector(showInbox))
        default: ("sidebar.trailing", "Members", #selector(toggleMembers))
        }
        let i = NSToolbarItem(itemIdentifier: id)
        i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)
        i.label = tip
        i.toolTip = tip
        i.target = self
        i.action = action
        i.isBordered = true
        return i
    }

    func validateToolbarItem(_ i: NSToolbarItem) -> Bool { i.itemIdentifier.rawValue == "search" ? channel != nil : Store.shared.isReady }

    /// Shows only the buttons that mean something for what's open.
    private func updateToolbar() {
        for i in window.toolbar?.items ?? [] {
            switch i.itemIdentifier.rawValue {
            case "call":
                let on = Voice.shared.channel != nil && Voice.shared.channel?.id == channel?.id
                i.image = NSImage(systemSymbolName: on ? "phone.down.fill" : "phone", accessibilityDescription: "Call")
                i.isHidden = !(channel?.type.isPrivate ?? false)
            case "threads": i.isHidden = !(channel.map { $0.guildID != 0 && [.text, .news].contains($0.type) } ?? false)
            case "pins": i.isHidden = channel == nil || channel!.type.isForum
            default: break
            }
        }
        window.toolbar?.validateVisibleItems()
    }
}
