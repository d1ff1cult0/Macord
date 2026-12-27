import AppKit
import UniformTypeIdentifiers

/// Everything about a server that the people running it can change.
final class ServerSettings: NSObject, NSWindowDelegate {
    private static var current: ServerSettings?
    let window: NSWindow
    private let guild: Guild
    private let host = Panel(Theme.chat)
    private var tabs: [FlatButton] = []
    private var page: NSViewController?

    private typealias Entry = (title: String, symbol: String, needs: UInt64, make: (Guild) -> NSViewController)
    private static let pages: [Entry] = [
        ("Overview", "gearshape.fill", Permission.manageGuild, { OverviewPage($0) }),
        ("Roles", "person.2.badge.gearshape.fill", Permission.manageRoles, { RolesPage($0) }),
        ("Emoji", "face.smiling.inverse", Permission.manageExpressions | Permission.createExpressions, { EmojiPage($0) }),
        ("Sounds", "speaker.wave.2.fill", Permission.manageExpressions | Permission.createExpressions, { SoundsPage($0) }),
        ("Invites", "link", Permission.manageGuild, { InvitesPage($0) }),
        ("Bans", "nosign", Permission.ban, { BansPage($0) }),
        ("Audit Log", "list.bullet.rectangle.fill", Permission.viewAuditLog, { AuditPage($0) }),
    ]
    private static func allowed(_ g: Guild) -> [Entry] { let p = Store.shared.permissions(g); return pages.filter { $0.needs & p != 0 } }
    static func available(_ g: Guild) -> Bool { !allowed(g).isEmpty }

    static func show(_ g: Guild, page: Int = 0) {
        if current?.guild.id != g.id { current?.window.close(); current = ServerSettings(g) }
        current!.open(page)
        current!.window.makeKeyAndOrderFront(nil)
    }

    /// For the test console.
    static func edit(role i: Int, of g: Guild) { if let r = g.roles[safe: i] { RoleEditor(g, r).present(in: current?.window) } }

    private init(_ g: Guild) {
        guild = g
        window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 820, height: 600), styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
        super.init()
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = "\(g.name) – Settings"
        window.isReleasedWhenClosed = false
        window.minSize = CGSize(width: 680, height: 420)
        window.backgroundColor = Theme.chat
        window.delegate = self
        let side = Panel(Theme.base)
        let name = NSTextField(labelWithString: g.name)
        name.font = .systemFont(ofSize: 13, weight: .semibold)
        name.textColor = Theme.secondary
        name.lineBreakMode = .byTruncatingTail
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let list = NSStackView(views: [name])
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 4
        list.setCustomSpacing(10, after: name)
        for (i, e) in ServerSettings.allowed(g).enumerated() {
            let b = FlatButton(e.title, e.symbol, look: .tab) { [weak self] in self?.open(i) }
            b.leading = true
            b.setAccessibilityRole(.radioButton)
            tabs.append(b)
            list.addArrangedSubview(b)
            b.widthAnchor.constraint(equalToConstant: 176).isActive = true
        }
        let v = window.contentView!
        for x in [side, host] { x.translatesAutoresizingMaskIntoConstraints = false; v.addSubview(x) }
        list.translatesAutoresizingMaskIntoConstraints = false
        side.addSubview(list)
        NSLayoutConstraint.activate([
            side.topAnchor.constraint(equalTo: v.topAnchor), side.bottomAnchor.constraint(equalTo: v.bottomAnchor), side.leadingAnchor.constraint(equalTo: v.leadingAnchor), side.widthAnchor.constraint(equalToConstant: 200),
            host.topAnchor.constraint(equalTo: v.topAnchor), host.bottomAnchor.constraint(equalTo: v.bottomAnchor), host.leadingAnchor.constraint(equalTo: side.trailingAnchor), host.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            list.topAnchor.constraint(equalTo: side.topAnchor, constant: 48), list.leadingAnchor.constraint(equalTo: side.leadingAnchor, constant: 12), list.widthAnchor.constraint(equalToConstant: 176),
        ])
        window.center()
        Store.shared.observe(self) { [weak self] c in
            guard let self, case .guild(self.guild.id) = c else { return }
            (self.page as? ServerPage)?.refresh()
        }
    }

    private func open(_ i: Int) {
        let e = ServerSettings.allowed(guild)
        guard let entry = e[safe: i] ?? e.first else { window.close(); return }
        for (k, b) in tabs.enumerated() { b.isOn = k == i }
        page?.view.removeFromSuperview()
        page = entry.make(guild)
        host.pin(page!.view)
    }

    func windowWillClose(_ n: Notification) {
        DispatchQueue.main.async { if ServerSettings.current === self { ServerSettings.current = nil }; Soundboard.shared.forget(); Memory.trim() }
    }
}

/// A title, buttons beside it, and a list or a form below.
class ServerPage: NSViewController {
    let guild: Guild
    let top = NSStackView()
    let note = NSTextField(wrappingLabelWithString: "")
    init(_ g: Guild, _ title: String) { guild = g; super.init(nibName: nil, bundle: nil); self.title = title }
    required init?(coder: NSCoder) { fatalError() }
    var path: String { "/guilds/\(guild.id)" }

    override func loadView() {
        view = NSView()
        let t = NSTextField(labelWithString: title ?? "")
        t.font = .systemFont(ofSize: 18, weight: .bold)
        top.addArrangedSubview(t)
        top.addArrangedSubview(NSView())
        note.textColor = Theme.secondary
        note.font = Theme.font(-1)
        let c = content()
        for v in [top, note, c] { v.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(v) }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: view.topAnchor, constant: 40), top.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 28), top.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -28), top.heightAnchor.constraint(equalToConstant: 32),
            note.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 6), note.leadingAnchor.constraint(equalTo: top.leadingAnchor), note.trailingAnchor.constraint(equalTo: top.trailingAnchor),
            c.topAnchor.constraint(equalTo: note.bottomAnchor, constant: 10), c.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20), c.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20), c.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -12),
        ])
        refresh()
    }
    func content() -> NSView { NSView() }
    func refresh() {}

    /// Asks for a picture and hands it over as the data URL Discord wants.
    static func choose(_ types: [UTType], limit: Int, _ then: (String, URL) -> Void) {
        let p = NSOpenPanel()
        p.allowedContentTypes = types
        guard p.runModal() == .OK, let u = p.url, let raw = try? Data(contentsOf: u, options: .mappedIfSafe) else { return }
        var data = raw
        let ext = u.pathExtension.lowercased()
        var type = UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
        // Shrinks stills that are too big. Moving ones would stop moving.
        if types.contains(.png), ext != "gif", raw.count > limit || !["png", "jpg", "jpeg", "webp"].contains(ext), let src = CGImageSourceCreateWithData(raw as CFData, nil) {
            for size in [1024, 512, 256, 128] {
                let o = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: size, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary
                guard let d = CGImageSourceCreateThumbnailAtIndex(src, 0, o).flatMap({ NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }) else { break }
                data = d
                type = "image/png"
                if d.count <= limit { break }
            }
        }
        guard data.count <= limit else { Alert.show("That file is too big", "The most Discord takes here is \(ByteCountFormatter.string(fromByteCount: Int64(limit), countStyle: .file))."); return }
        then("data:\(type);base64,\(data.base64EncodedString())", u)
    }
    static func report(_ title: String) -> API.Handler { { if !$0.ok { Alert.show(title, $0.problem) } } }
}

/// A page that's a list of things with buttons.
class ServerList: ServerPage, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    struct Item {
        var title: String, detail = ""
        var user: User?, picture: String?, color: NSColor?, symbol: String?
        var actions: [(symbol: String, tip: String, run: (NSView) -> Void)] = []
        var open: (() -> Void)?
    }
    private(set) var items: [Item] = []
    private var shown: [Item] = []
    let table = ListTable()
    let search = SearchField("Search")
    var empty: String { "Nothing here yet." }

    func set(_ l: [Item]) { items = l; filter() }
    func fail(_ s: String) { items = []; shown = []; table.reloadData(); note.stringValue = s }

    override func content() -> NSView {
        table.dataSource = self
        table.delegate = self
        table.clicked = { [weak self] in self?.shown[safe: $0]?.open?() }
        search.delegate = self
        search.widthAnchor.constraint(equalToConstant: 170).isActive = true
        search.heightAnchor.constraint(equalToConstant: 30).isActive = true
        top.insertArrangedSubview(search, at: 2)
        return table.scrolling()
    }
    func controlTextDidChange(_ n: Notification) { filter() }
    private func filter() {
        let q = search.stringValue.lowercased()
        shown = q.isEmpty ? items : items.filter { ($0.title + " " + $0.detail).lowercased().contains(q) }
        note.stringValue = items.isEmpty ? empty : caption
        table.reloadData()
    }
    var caption: String { "" }

    func numberOfRows(in t: NSTableView) -> Int { shown.count }
    func tableView(_ t: NSTableView, heightOfRow r: Int) -> CGFloat { 52 }
    func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row: Int) -> NSView? {
        let v = t.makeView(withIdentifier: .init("item"), owner: nil) as? Cell ?? Cell("item")
        v.show(shown[row])
        return v
    }

    private final class Cell: HoverCell {
        private let picture = ImageLayer(), avatar = AvatarView()
        private var item = Item(title: ""), buttons: [IconButton] = []
        override init(_ id: String) { super.init(id); addSubview(avatar); layer!.addSublayer(picture); picture.contentsGravity = .resizeAspect }
        required init?(coder: NSCoder) { fatalError() }
        func show(_ i: Item) {
            item = i
            avatar.isHidden = i.user == nil
            if let u = i.user { avatar.show(u) }
            picture.isHidden = i.picture == nil
            picture.show(i.picture, pixels: 96)
            buttons.forEach { $0.removeFromSuperview() }
            buttons = []
            for a in i.actions {
                weak var made: IconButton?
                let b = IconButton(a.symbol, a.tip, size: 14) { if let made { a.run(made) } }
                made = b
                addSubview(b)
                buttons.append(b)
            }
            setAccessibilityLabel(i.title + (i.detail.isEmpty ? "" : ", " + i.detail))
            needsLayout = true
            needsDisplay = true
        }
        override func layout() {
            super.layout()
            avatar.frame = CGRect(x: 10, y: 10, width: 32, height: 32)
            picture.frame = CGRect(x: 10, y: 10, width: 32, height: 32)
            for (i, b) in buttons.reversed().enumerated() { b.frame = CGRect(x: bounds.width - 42 - CGFloat(i) * 34, y: 10, width: 32, height: 32) }
        }
        override func draw(_ d: NSRect) {
            Theme.line.setFill()
            CGRect(x: 8, y: bounds.height - 1, width: bounds.width - 16, height: 1).fill()
            background(selected: false, bounds.insetBy(dx: 4, dy: 2))
            var x: CGFloat = 54
            if let c = item.color { c.setFill(); NSBezierPath(ovalIn: CGRect(x: 19, y: 19, width: 14, height: 14)).fill() } else if let s = item.symbol { Theme.draw(symbol: s, in: CGRect(x: 10, y: 10, width: 32, height: 32), size: 15, color: Theme.secondary) } else if item.user == nil, item.picture == nil { x = 12 }
            let w = bounds.width - x - 20 - CGFloat(buttons.count) * 34
            item.title.draw(in: CGRect(x: x, y: item.detail.isEmpty ? 17 : 8, width: w, height: 19), Theme.font(-0.5, .medium), Theme.text)
            item.detail.draw(in: CGRect(x: x, y: 27, width: w, height: 16), Theme.font(-2), Theme.secondary)
        }
    }
}

// MARK: - Overview

private final class OverviewPage: ServerPage {
    private let form = NSStackView()
    private var name: NSTextField!, about: NSTextField!
    private let icon = AvatarView(size: 72)
    private let notify = NSPopUpButton(), verify = NSPopUpButton(), filter = NSPopUpButton(), system = NSPopUpButton(), afk = NSPopUpButton(), after = NSPopUpButton()
    private var texts: [Channel] = [], voices: [Channel] = []
    private var picture: String?
    private static let waits = [60, 300, 900, 1800, 3600]
    private var loaded = false

    init(_ g: Guild) { super.init(g, "Overview") }
    required init?(coder: NSCoder) { fatalError() }

    override func content() -> NSView {
        form.orientation = .vertical
        form.alignment = .leading
        form.spacing = 6
        icon.show(guild)
        let change = TextButton("Change Picture…") { [weak self] in
            ServerPage.choose([.png, .jpeg, .gif, .webP, .heic], limit: 8 << 20) { d, _ in
                guard let self else { return }
                API.shared.patch(self.path, ["icon": d]) { r in if r.ok { self.guild.update(r.json); self.icon.show(self.guild) } else { Alert.show("Couldn't change the picture", r.problem) } }
            }
        }
        let head = NSStackView(views: [icon, change])
        head.spacing = 16
        form.addArrangedSubview(head)
        form.setCustomSpacing(16, after: head)
        name = NSTextField(string: guild.name)
        about = NSTextField(string: "")
        about.placeholderString = "What is this server about?"
        for (t, f) in [("Name", name!), ("Description", about!)] { row(t, f); f.controlSize = .large; f.widthAnchor.constraint(equalToConstant: 420).isActive = true }
        notify.addItems(withTitles: ["All messages", "Only mentions"])
        verify.addItems(withTitles: ["None", "A verified email address", "On Discord for more than 5 minutes", "A member here for more than 10 minutes", "A verified phone number"])
        filter.addItems(withTitles: ["Don't check anything", "Check members without a role", "Check everyone"])
        texts = guild.channels.filter { $0.type == .text }
        voices = guild.channels.filter { $0.type == .voice }
        system.addItems(withTitles: ["None"]); texts.forEach { system.menu!.addItem(MenuItem("#" + $0.name)) }
        afk.addItems(withTitles: ["None"]); voices.forEach { afk.menu!.addItem(MenuItem($0.name)) }
        after.addItems(withTitles: OverviewPage.waits.map { "after \($0 / 60) min" })
        row("Notify members about", notify)
        row("To talk here, people need", verify)
        row("Look for sensitive pictures", filter)
        row("Welcome messages go to", system)
        row("Idle people move to", NSStackView(views: [afk, after]))
        let save = TextButton("Save", prominent: true) { [weak self] in self?.save() }
        let buttons = NSStackView(views: [save])
        if guild.ownerID == Store.shared.me.id { buttons.addArrangedSubview(TextButton("Delete Server…", destructive: true) { [weak self] in self?.remove() }) }
        form.setCustomSpacing(18, after: form.arrangedSubviews.last!)
        form.addArrangedSubview(buttons)
        form.edgeInsets = NSEdgeInsets(top: 4, left: 8, bottom: 16, right: 8)

        let s = NSScrollView(), clip = Flipped()
        s.contentView = clip
        s.drawsBackground = false
        s.hasVerticalScroller = true
        s.autohidesScrollers = true
        form.translatesAutoresizingMaskIntoConstraints = false
        s.documentView = form
        NSLayoutConstraint.activate([form.topAnchor.constraint(equalTo: clip.topAnchor), form.leadingAnchor.constraint(equalTo: clip.leadingAnchor), form.trailingAnchor.constraint(equalTo: clip.trailingAnchor)])
        load()
        return s
    }
    private final class Flipped: NSClipView { override var isFlipped: Bool { true } }

    private func row(_ t: String, _ v: NSView) {
        let l = NSTextField(labelWithString: t)
        l.font = Theme.font(-2, .medium)
        l.textColor = Theme.secondary
        form.addArrangedSubview(l)
        form.addArrangedSubview(v)
        form.setCustomSpacing(14, after: v)
    }

    private func load() {
        API.shared.get(path) { [weak self] r in
            guard let self else { return }
            guard r.ok else { self.note.stringValue = r.problem; return }
            let j = r.json
            self.about.stringValue = j["description"].text
            self.notify.selectItem(at: min(1, j["default_message_notifications"].int ?? 0))
            self.verify.selectItem(at: min(4, j["verification_level"].int ?? 0))
            self.filter.selectItem(at: min(2, j["explicit_content_filter"].int ?? 0))
            self.system.selectItem(at: (self.texts.firstIndex { $0.id == j["system_channel_id"].id } ?? -1) + 1)
            self.afk.selectItem(at: (self.voices.firstIndex { $0.id == j["afk_channel_id"].id } ?? -1) + 1)
            self.after.selectItem(at: OverviewPage.waits.firstIndex(of: j["afk_timeout"].int ?? 300) ?? 1)
            self.loaded = true
        }
    }

    private func save() {
        // Without knowing what it was, saving would set everything back to the first choice.
        guard loaded else { NSSound.beep(); return }
        let n = name.stringValue.trimmingCharacters(in: .whitespaces)
        guard n.count >= 2 else { Alert.show("That name is too short", "Use at least two characters."); return }
        let id = { (l: [Channel], p: NSPopUpButton) -> Any in l[safe: p.indexOfSelectedItem - 1].map { String($0.id) } ?? NSNull() }
        let body: [String: Any] = ["name": n, "description": about.stringValue.isEmpty ? NSNull() : about.stringValue as Any, "default_message_notifications": notify.indexOfSelectedItem, "verification_level": verify.indexOfSelectedItem,
                                   "explicit_content_filter": filter.indexOfSelectedItem, "system_channel_id": id(texts, system), "afk_channel_id": id(voices, afk), "afk_timeout": OverviewPage.waits[max(0, after.indexOfSelectedItem)]]
        note.stringValue = "Saving…"
        API.shared.patch(path, body) { [weak self] r in self?.note.stringValue = r.ok ? "Saved." : r.problem }
    }

    private func remove() {
        let g = guild
        Alert.ask("Delete \(g.name)?", "Every channel and message goes, for everyone, and nobody can bring it back. Type the server's name to confirm.", placeholder: g.name, button: "Delete Server") { typed in
            guard typed == g.name else { Alert.show("Not deleted", "The name didn't match."); return }
            API.shared.post("/guilds/\(g.id)/delete") { [weak self] r in if r.ok { self?.view.window?.close() } else { Alert.show("Couldn't delete the server", r.problem) } }
        }
    }
}

// MARK: - Roles

private final class RolesPage: ServerList {
    init(_ g: Guild) { super.init(g, "Roles") }
    required init?(coder: NSCoder) { fatalError() }
    override var caption: String { "The highest role with a colour gives people theirs. You can change the roles below your own." }

    override func content() -> NSView {
        let v = super.content()
        top.addArrangedSubview(TextButton("New Role") { [weak self] in
            guard let self else { return }
            API.shared.post(self.path + "/roles", ["name": "new role"]) { r in
                guard r.ok else { Alert.show("Couldn't make a role", r.problem); return }
                RoleEditor(self.guild, Role(r.json)).present(in: self.view.window)
            }
        })
        return v
    }

    private var mine: Int32 { guild.ownerID == Store.shared.me.id ? .max : guild.members[Store.shared.me.id]?.roles.compactMap { guild.role($0)?.position }.max() ?? 0 }

    override func refresh() {
        let limit = mine, w = { [weak self] in self?.view.window }
        set(guild.roles.map { r in
            var i = Item(title: r.name, detail: r.id == guild.id ? "Everyone has this one" : [r.managed ? "Belongs to an app" : "", r.hoist ? "Shown apart" : "", r.permissions & Permission.administrator != 0 ? "Administrator" : ""].filter { !$0.isEmpty }.joined(separator: " · "), color: Theme.color(r.color) ?? .systemGray)
            guard r.position < limit else { i.actions = [("lock.fill", "At or above your own highest role", { _ in })]; return i }
            let edit = { [weak self] in if let self { RoleEditor(self.guild, r).present(in: w()) } }
            i.open = edit
            i.actions = [("pencil", "Edit", { _ in edit() })]
            if r.id != guild.id {
                i.actions = [("arrow.up", "Move up", { [weak self] _ in self?.move(r, -1) }), ("arrow.down", "Move down", { [weak self] _ in self?.move(r, 1) })] + i.actions
                if !r.managed { i.actions.append(("trash", "Delete", { [weak self] _ in
                    guard let self else { return }
                    Alert.confirm("Delete the role “\(r.name)”?", "Everyone who has it loses it.", "Delete") { API.shared.delete(self.path + "/roles/\(r.id)", ServerPage.report("Couldn't delete the role")) }
                })) }
            }
            return i
        })
    }

    private func move(_ r: Role, _ d: Int) {
        var l = guild.roles.filter { $0.id != guild.id }
        guard let i = l.firstIndex(where: { $0.id == r.id }), l.indices.contains(i + d), l[i + d].position < mine else { NSSound.beep(); return }
        l.swapAt(i, i + d)
        let n = l.count
        // Only what's below you may be sent along.
        let body = l.enumerated().filter { $0.element.position < mine }.map { ["id": String($0.element.id), "position": n - $0.offset] as [String: Any] }
        API.shared.patch(path + "/roles", body) { [weak self] r in
            guard let self else { return }
            guard r.ok else { Alert.show("Couldn't move the role", r.problem); return }
            if r.json.isArray { self.guild.roles = r.json.map(Role.init); self.guild.sortRoles() }
            self.refresh()
        }
    }
}

/// What roles can allow, in the order people look for them.
enum Rights {
    static let list: [(String, [(String, UInt64)])] = [
        ("Server", [("Administrator: everything, everywhere", 1 << 3), ("Manage the server", 1 << 5), ("Manage roles", 1 << 28), ("Manage channels", 1 << 4), ("See the audit log", 1 << 7), ("Add emoji, stickers and sounds", 1 << 43), ("Manage emoji, stickers and sounds", 1 << 30), ("Manage webhooks", 1 << 29)]),
        ("Members", [("Invite people", 1 << 0), ("Change their nickname", 1 << 26), ("Change others' nicknames", 1 << 27), ("Kick", 1 << 1), ("Ban", 1 << 2), ("Time out", 1 << 40)]),
        ("Text", [("See channels", 1 << 10), ("Send messages", 1 << 11), ("Send messages in threads", 1 << 38), ("Make public threads", 1 << 35), ("Make private threads", 1 << 36), ("Show link previews", 1 << 14), ("Attach files", 1 << 15), ("React", 1 << 6), ("Use emoji from elsewhere", 1 << 18), ("Use stickers from elsewhere", 1 << 37), ("Mention @everyone and all roles", 1 << 17), ("Delete others' messages", 1 << 13), ("Pin messages", 1 << 51), ("Manage threads", 1 << 34), ("Read older messages", 1 << 16), ("Send voice messages", 1 << 46), ("Make polls", 1 << 49), ("Use app commands", 1 << 31)]),
        ("Voice", [("Join", 1 << 20), ("Speak", 1 << 21), ("Camera and screen sharing", 1 << 9), ("Use the soundboard", 1 << 42), ("Use sounds from elsewhere", 1 << 45), ("Speak without push-to-talk", 1 << 25), ("Be heard over others", 1 << 8), ("Mute others", 1 << 22), ("Deafen others", 1 << 23), ("Move others", 1 << 24), ("Ask to speak on stages", 1 << 32), ("Manage events", 1 << 33)]),
    ]
    /// The ones that make sense for one channel.
    static func forChannel(voice: Bool) -> [(String, UInt64)] {
        let base: [(String, UInt64)] = [("See this channel", 1 << 10), ("Manage this channel", 1 << 4), ("Manage permissions", 1 << 28), ("Invite people", 1 << 0)]
        let skip: UInt64 = 1 << 10
        return base + (voice ? list[3].1.filter { $0.1 != 1 << 33 } + list[2].1.filter { [1 << 11, 1 << 13, 1 << 15, 1 << 16].contains($0.1) } : list[2].1.filter { $0.1 != skip })
    }
}

private final class RoleEditor: SheetController {
    private let guild: Guild, role: Role
    private var name: NSTextField!
    private let color = NSColorWell(style: .minimal)
    private let colored = NSButton(checkboxWithTitle: "Colour", target: nil, action: nil)
    private let hoist = NSButton(checkboxWithTitle: "Show these members apart from the rest", target: nil, action: nil)
    private let mention = NSButton(checkboxWithTitle: "Anyone can mention this role", target: nil, action: nil)
    private var boxes: [(NSButton, UInt64)] = []

    init(_ g: Guild, _ r: Role) { guild = g; role = r; super.init(r.id == g.id ? "What everyone can do" : "Edit role", confirm: "Save") }
    required init?(coder: NSCoder) { fatalError() }

    override func build() {
        name = field("Name", role.name)
        if role.id != guild.id {
            add(label("Name")); add(name)
            colored.state = role.color == 0 ? .off : .on
            color.color = Theme.color(role.color) ?? .systemTeal
            color.widthAnchor.constraint(equalToConstant: 44).isActive = true
            add(NSStackView(views: [colored, color, NSView()]))
            hoist.state = role.hoist ? .on : .off
            mention.state = role.mentionable ? .on : .off
            add(hoist); add(mention)
        }
        let mine = Store.shared.permissions(guild)
        let list = NSStackView()
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 5
        list.edgeInsets = NSEdgeInsets(top: 8, left: 10, bottom: 10, right: 10)
        for (t, l) in Rights.list {
            let h = label(t)
            list.addArrangedSubview(h)
            for (n, bit) in l {
                let b = NSButton(checkboxWithTitle: n, target: nil, action: nil)
                b.state = role.permissions & bit != 0 ? .on : .off
                b.isEnabled = mine & bit != 0
                boxes.append((b, bit))
                list.addArrangedSubview(b)
            }
            list.setCustomSpacing(12, after: list.arrangedSubviews.last!)
        }
        add(SheetController.scrolling(list, height: 270))
    }

    override func submit() {
        var p = role.permissions
        for (b, bit) in boxes where b.isEnabled { p = b.state == .on ? p | bit : p & ~bit }
        var body: [String: Any] = ["permissions": String(p)]
        if role.id != guild.id {
            let n = name.stringValue.trimmingCharacters(in: .whitespaces)
            guard !n.isEmpty else { NSSound.beep(); return }
            var rgb = 0
            if colored.state == .on, let c = color.color.usingColorSpace(.sRGB) { rgb = max(1, Int((c.redComponent * 255).rounded()) << 16 | Int((c.greenComponent * 255).rounded()) << 8 | Int((c.blueComponent * 255).rounded())) }
            body["name"] = n
            // A gradient or glow would be lost, so only send a colour that changed.
            if rgb != Int(role.color) { body["color"] = rgb }
            body["hoist"] = hoist.state == .on
            body["mentionable"] = mention.state == .on
        }
        API.shared.patch("/guilds/\(guild.id)/roles/\(role.id)", body, ServerPage.report("Couldn't save the role"))
        close()
    }
}

/// Who may do what in one channel.
final class ChannelRights: SheetController {
    private let channel: Channel, guild: Guild
    private let who = NSPopUpButton()
    private let holder = NSView()
    private var rows: [(NSSegmentedControl, UInt64)] = []
    private var subjects: [(id: Snowflake, member: Bool)] = []
    private var shown = 0

    init?(_ c: Channel) {
        guard let g = Store.shared.guilds[c.guildID] else { return nil }
        channel = c; guild = g
        super.init("Permissions in \(c.type.isVoice || c.type == .category ? "" : "#")\(c.name)", confirm: "Save")
    }
    required init?(coder: NSCoder) { fatalError() }

    override func build() {
        let s = Store.shared
        subjects = guild.roles.reversed().filter { $0.id == guild.id }.map { ($0.id, false) } + guild.roles.filter { $0.id != guild.id }.map { ($0.id, false) }
        for o in channel.overwrites where o.isMember { subjects.append((o.id, true)) }
        for x in subjects {
            let name = x.member ? s.user(x.id).map { s.name($0, in: guild.id) } ?? "Someone" : guild.role(x.id)?.name ?? ""
            who.menu!.addItem(MenuItem(name + (channel.overwrites.contains { $0.id == x.id && ($0.allow | $0.deny) != 0 } ? "  •" : "")))
        }
        who.target = self
        who.action = #selector(changed)
        add(NSStackView(views: [label("For"), who, NSView()]))
        add(label("✕ never, — as set for the server, ✓ always. A dot marks who has something set here."))
        holder.heightAnchor.constraint(equalToConstant: 300).isActive = true
        add(holder)
        fill()
    }

    private func fill() {
        let x = subjects[shown], o = channel.overwrites.first { $0.id == x.id }, mine = Store.shared.permissions(channel)
        rows = []
        let list = NSStackView()
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 6
        list.edgeInsets = NSEdgeInsets(top: 8, left: 10, bottom: 10, right: 10)
        for (n, bit) in Rights.forChannel(voice: channel.type.isVoice) {
            let c = NSSegmentedControl(labels: ["✕", "—", "✓"], trackingMode: .selectOne, target: nil, action: nil)
            c.controlSize = .small
            c.selectedSegment = (o?.deny ?? 0) & bit != 0 ? 0 : (o?.allow ?? 0) & bit != 0 ? 2 : 1
            c.isEnabled = mine & bit != 0
            c.setAccessibilityLabel(n)
            rows.append((c, bit))
            let r = NSStackView(views: [c, NSTextField(labelWithString: n)])
            r.spacing = 10
            list.addArrangedSubview(r)
        }
        holder.subviews.forEach { $0.removeFromSuperview() }
        holder.pin(SheetController.scrolling(list, height: nil))
    }

    @objc private func changed() { save { [weak self] in guard let self else { return }; self.shown = self.who.indexOfSelectedItem; self.fill() } }

    private func save(_ then: @escaping () -> Void) {
        let x = subjects[shown], o = channel.overwrites.first { $0.id == x.id }
        var allow = o?.allow ?? 0, deny = o?.deny ?? 0
        for (c, bit) in rows where c.isEnabled {
            allow &= ~bit; deny &= ~bit
            if c.selectedSegment == 0 { deny |= bit } else if c.selectedSegment == 2 { allow |= bit }
        }
        guard allow != o?.allow ?? 0 || deny != o?.deny ?? 0 else { then(); return }
        let path = "/channels/\(channel.id)/permissions/\(x.id)"
        let done: API.Handler = { r in if r.ok { then() } else { Alert.show("Couldn't change the permissions", r.problem) } }
        if allow == 0, deny == 0 { API.shared.delete(path, done) } else { API.shared.put(path, ["id": String(x.id), "type": x.member ? 1 : 0, "allow": String(allow), "deny": String(deny)] as [String: Any], done) }
    }
    override func submit() { save { [weak self] in self?.close() } }
}

extension SheetController {
    /// A tall list in a frame of its own.
    static func scrolling(_ v: NSView, height: CGFloat?) -> NSView {
        final class Clip: NSClipView { override var isFlipped: Bool { true } }
        let p = Panel(Theme.field, border: Theme.line, radius: 8), s = NSScrollView(), clip = Clip()
        s.contentView = clip
        clip.drawsBackground = false
        s.drawsBackground = false
        s.hasVerticalScroller = true
        s.autohidesScrollers = true
        v.translatesAutoresizingMaskIntoConstraints = false
        s.documentView = v
        p.contentView = s
        NSLayoutConstraint.activate([v.topAnchor.constraint(equalTo: clip.topAnchor), v.leadingAnchor.constraint(equalTo: clip.leadingAnchor), v.trailingAnchor.constraint(equalTo: clip.trailingAnchor)])
        if let height { p.heightAnchor.constraint(equalToConstant: height).isActive = true }
        return p
    }
}

// MARK: - Emoji and sounds

private final class EmojiPage: ServerList {
    init(_ g: Guild) { super.init(g, "Emoji") }
    required init?(coder: NSCoder) { fatalError() }
    override var caption: String { let a = guild.emojis.filter(\.animated).count; return "\(guild.emojis.count - a) still, \(a) moving. Pictures up to 256 KB." }

    override func content() -> NSView {
        let v = super.content()
        top.addArrangedSubview(TextButton("Add Emoji…") { [weak self] in
            ServerPage.choose([.png, .jpeg, .gif, .webP], limit: 256 << 10) { d, u in
                guard let self else { return }
                Alert.ask("Name this emoji", "People type it between colons.", value: EmojiPage.clean(u.deletingPathExtension().lastPathComponent), button: "Add") { n in
                    API.shared.post(self.path + "/emojis", ["name": EmojiPage.clean(n), "image": d], ServerPage.report("Couldn't add the emoji"))
                }
            }
        })
        return v
    }
    private static func clean(_ s: String) -> String { let n = String(s.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "_" }.prefix(32)); return n.count < 2 ? n + "__" : n }

    override func refresh() {
        set(guild.emojis.sorted { $0.name.lowercased() < $1.name.lowercased() }.map { e in
            Item(title: ":\(e.name):", detail: e.animated ? "Moves" : "", picture: CDN.emoji(e.id, animated: false, pixels: 96), actions: [
                ("pencil", "Rename", { [weak self] _ in if let self { Alert.ask("Rename emoji", value: e.name, button: "Save") { API.shared.patch(self.path + "/emojis/\(e.id)", ["name": EmojiPage.clean($0)], ServerPage.report("Couldn't rename it")) } } }),
                ("trash", "Delete", { [weak self] _ in if let self { Alert.confirm("Delete :\(e.name):?", "It also disappears from messages that use it.", "Delete") { API.shared.delete(self.path + "/emojis/\(e.id)", ServerPage.report("Couldn't delete it")) } } }),
            ])
        })
    }
}

private final class SoundsPage: ServerList {
    init(_ g: Guild) { super.init(g, "Sounds") }
    required init?(coder: NSCoder) { fatalError() }
    override var caption: String { "MP3 or Ogg, up to 512 KB and 5 seconds." }
    override var empty: String { "No sounds yet. MP3 or Ogg, up to 512 KB and 5 seconds." }

    override func content() -> NSView {
        let v = super.content()
        top.addArrangedSubview(TextButton("Add Sound…") { [weak self] in
            ServerPage.choose([.mp3, UTType(filenameExtension: "ogg") ?? .audio], limit: 512 << 10) { d, u in
                guard let self else { return }
                Alert.ask("Name this sound", value: String(u.deletingPathExtension().lastPathComponent.prefix(32)), button: "Add") { n in
                    API.shared.post(self.path + "/soundboard-sounds", ["name": n, "sound": d, "volume": 1] as [String: Any]) { r in if r.ok { Soundboard.shared.changed(self.guild.id) } else { Alert.show("Couldn't add the sound", r.problem) } }
                }
            }
        })
        return v
    }

    override func refresh() {
        Soundboard.shared.load(guild.id) { [weak self] l, problem in
            guard let self else { return }
            guard let l else { self.fail(problem); return }
            self.set(l.map { s in
                Item(title: (s.emoji.flatMap { $0.id == 0 ? $0.name + " " : nil } ?? "") + s.name, symbol: "speaker.wave.2.fill", actions: [
                    ("play.fill", "Listen", { _ in Soundboard.shared.play(s.url, volume: Float(s.volume)) }),
                    ("pencil", "Rename", { [weak self] _ in if let self { Alert.ask("Rename sound", value: s.name, button: "Save") { self.send("PATCH", s, ["name": $0]) } } }),
                    ("trash", "Delete", { [weak self] _ in if let self { Alert.confirm("Delete “\(s.name)”?", "", "Delete") { self.send("DELETE", s, nil) } } }),
                ])
            })
        }
    }
    private func send(_ method: String, _ s: Soundboard.Sound, _ body: Any?) {
        API.shared.send(method, path + "/soundboard-sounds/\(s.id)", body: body) { r in if r.ok { Soundboard.shared.changed(self.guild.id) } else { Alert.show("That didn't work", r.problem) } }
    }
}

// MARK: - Invites, bans and the log

private final class InvitesPage: ServerList {
    init(_ g: Guild) { super.init(g, "Invites") }
    required init?(coder: NSCoder) { fatalError() }
    override var empty: String { "There are no invites that still work." }
    override func refresh() { if items.isEmpty { load() } }
    private func load() {
        API.shared.get(path + "/invites") { [weak self] r in
            guard let self else { return }
            guard r.ok else { self.fail(r.problem); return }
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let plain = ISO8601DateFormatter()
            self.set(r.json.map { j in
                let code = j["code"].text, u = j["inviter"].exists ? Store.shared.intern(j["inviter"]) : nil
                let end = j["expires_at"].string.flatMap { f.date(from: $0) ?? plain.date(from: $0) }
                let max = j["max_uses"].int ?? 0
                return Item(title: code, detail: "#\(j["channel"]["name"].text) · used \(j["uses"].int ?? 0)\(max > 0 ? " of \(max)" : "") times · \(end.map { "ends \(Theme.ago($0))" } ?? "never ends")\(u.map { " · by \($0.name)" } ?? "")", user: u, symbol: "link", actions: [
                    ("doc.on.doc", "Copy link", { _ in Actions.copy("https://discord.gg/\(code)") }),
                    ("trash", "Revoke", { [weak self] _ in Alert.confirm("Revoke this invite?", "The link stops working.", "Revoke") { API.shared.delete("/invites/\(code)") { r in if r.ok { self?.load() } else { Alert.show("Couldn't revoke it", r.problem) } } } }),
                ])
            })
        }
    }
}

private final class BansPage: ServerList {
    init(_ g: Guild) { super.init(g, "Bans") }
    required init?(coder: NSCoder) { fatalError() }
    override var empty: String { "Nobody is banned." }
    override func refresh() { if items.isEmpty { load() } }
    private func load() {
        let p = path + "/bans"
        API.shared.get(p, ["limit": "1000"]) { [weak self] r in
            guard let self else { return }
            guard r.ok else { self.fail(r.problem); return }
            self.set(r.json.map { j in
                let u = User(j["user"])
                return Item(title: u.name, detail: j["reason"].string.map { $0.removingPercentEncoding ?? $0 } ?? u.tag, user: u, actions: [("arrow.uturn.backward", "Unban", { [weak self] _ in
                    Alert.confirm("Unban \(u.name)?", "They can join again with an invite.", "Unban", destructive: false) { API.shared.delete("\(p)/\(u.id)") { r in if r.ok { self?.load() } else { Alert.show("Couldn't unban them", r.problem) } } }
                })])
            })
        }
    }
}

private final class AuditPage: ServerList {
    init(_ g: Guild) { super.init(g, "Audit Log") }
    required init?(coder: NSCoder) { fatalError() }
    override var caption: String { "The last 100 things that changed." }
    override func refresh() { if items.isEmpty { load() } }

    private static let words: [Int: String] = [
        1: "changed the server", 10: "made the channel", 11: "changed the channel", 12: "deleted the channel", 13: "set permissions in", 14: "changed permissions in", 15: "removed permissions in", 20: "kicked", 21: "removed idle members", 22: "banned", 23: "unbanned", 24: "changed", 25: "changed the roles of", 26: "moved people to another channel", 27: "disconnected people from voice", 28: "added the app",
        30: "made the role", 31: "changed the role", 32: "deleted the role", 40: "made an invite", 41: "changed an invite", 42: "revoked an invite", 50: "made the webhook", 51: "changed the webhook", 52: "deleted the webhook", 60: "added the emoji", 61: "changed the emoji", 62: "deleted the emoji", 72: "deleted messages by", 73: "deleted many messages in", 74: "pinned a message by", 75: "unpinned a message by",
        80: "added an integration", 81: "changed an integration", 82: "removed an integration", 83: "started a stage", 84: "changed a stage", 85: "ended a stage", 90: "added the sticker", 91: "changed the sticker", 92: "deleted the sticker", 100: "planned the event", 101: "changed the event", 102: "cancelled the event", 110: "made the thread", 111: "changed the thread", 112: "deleted the thread",
        121: "changed who may use a command", 130: "added the sound", 131: "changed the sound", 132: "deleted the sound", 140: "made an AutoMod rule", 141: "changed an AutoMod rule", 142: "deleted an AutoMod rule", 143: "AutoMod blocked a message by", 144: "AutoMod flagged a message by", 145: "AutoMod timed out"]

    private func load() {
        API.shared.get(path + "/audit-logs", ["limit": "100"]) { [weak self] r in
            guard let self else { return }
            guard r.ok else { self.fail(r.problem); return }
            var people: [Snowflake: User] = [:]
            for u in r.json["users"] { let x = User(u); people[x.id] = x }
            let s = Store.shared
            self.set(r.json["audit_log_entries"].map { e in
                let by = people[e["user_id"].id], target = e["target_id"].id, type = e["action_type"].int ?? 0
                // Things that are gone are only named in the list of changes.
                let named = e["changes"].first { $0["key"].string == "name" }.map { $0["new_value"].string ?? $0["old_value"].text }
                let what = people[target]?.name ?? s.channels[target].map { ($0.type.isVoice ? "" : "#") + $0.name } ?? self.guild.role(target)?.name ?? self.guild.emojis.first { $0.id == target }?.name ?? named ?? ""
                let detail = [Theme.stamp(e["id"].id.date), e["reason"].string.map { "“\($0)”" } ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
                return Item(title: "\(by?.name ?? "Someone") \(AuditPage.words[type] ?? "did something (\(type))") \([1, 21, 26, 27, 40, 41, 42].contains(type) ? "" : what)", detail: detail, user: by, symbol: "gearshape")
            })
        }
    }
}
