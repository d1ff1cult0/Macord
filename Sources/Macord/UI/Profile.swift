import AppKit

final class ProfileController: NSViewController {
    private let user: User
    private let guild: Guild?
    private let stack = NSStackView()
    private let banner = NSView()
    private let bannerPicture = ImageLayer()
    private let note = NSTextField()

    static func popover(_ u: User, guild: Guild?) -> NSPopover {
        let p = NSPopover()
        p.behavior = .transient
        p.contentViewController = ProfileController(u, guild)
        return p
    }

    private init(_ u: User, _ g: Guild?) { user = u; guild = g; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let s = Store.shared
        view = Backdrop()
        banner.wantsLayer = true
        banner.layer!.backgroundColor = Theme.placeholders[user.placeholder % 6].withAlphaComponent(0.55).cgColor
        bannerPicture.contentsGravity = .resizeAspectFill
        banner.layer!.addSublayer(bannerPicture)
        let avatar = AvatarView(size: 76)
        avatar.show(user, guild: guild?.id ?? 0, status: s.status(of: user.id), pixels: 160)
        let name = NSTextField(labelWithString: s.name(user, in: guild?.id ?? 0))
        name.font = .systemFont(ofSize: 19, weight: .bold)
        name.isSelectable = true
        let tag = NSTextField(labelWithString: user.tag + (user.isBot ? " · app" : ""))
        tag.font = Theme.font(-1)
        tag.textColor = Theme.secondary
        tag.isSelectable = true
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        [name, tag].forEach(stack.addArrangedSubview)
        stack.setCustomSpacing(1, after: name)
        if let p = s.presences[user.id] { for a in p.activities.prefix(3) { let t = a.type == 4 ? (a.emoji.map { $0.id == 0 ? $0.name + " " : "" } ?? "") + (a.state ?? "") : [a.summary, a.details, a.state].compactMap { $0 }.joined(separator: "\n"); if !t.trimmingCharacters(in: .whitespaces).isEmpty { stack.addArrangedSubview(text(t)) } } }

        for v in [banner, avatar, stack] { v.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(v) }
        NSLayoutConstraint.activate([
            view.widthAnchor.constraint(equalToConstant: 310),
            banner.topAnchor.constraint(equalTo: view.topAnchor), banner.leadingAnchor.constraint(equalTo: view.leadingAnchor), banner.trailingAnchor.constraint(equalTo: view.trailingAnchor), banner.heightAnchor.constraint(equalToConstant: 88),
            avatar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16), avatar.centerYAnchor.constraint(equalTo: banner.bottomAnchor),
            stack.topAnchor.constraint(equalTo: avatar.bottomAnchor, constant: 8), stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16), stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16), stack.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -16),
        ])
        actions()
        load()
    }

    override func viewDidLayout() { super.viewDidLayout(); bannerPicture.frame = banner.bounds }

    private func text(_ s: String, secondary: Bool = false) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: s)
        l.font = Theme.font(-1)
        l.textColor = secondary ? Theme.secondary : Theme.text
        l.preferredMaxLayoutWidth = 278
        return l
    }
    private func heading(_ s: String) { let l = NSTextField(labelWithString: s); l.font = Theme.font(-2.5, .semibold); l.textColor = Theme.secondary; stack.addArrangedSubview(l); stack.setCustomSpacing(3, after: l) }

    private func actions() {
        let me = user.id == Store.shared.me.id
        let id = user.id
        var b: [NSView] = []
        if me { b.append(TextButton("Edit Profile") { [weak self] in self?.view.window?.close(); SettingsWindow.show() }) } else {
            b.append(TextButton("Message") { [weak self] in self?.view.window?.close(); Actions.openDM(id) { Navigator.shared?.open($0) } })
            if Store.shared.relationships[id] ?? .none == .none, !user.isBot { b.append(TextButton("Add Friend") { Actions.befriend(id) }) }
        }
        let u = user, g = guild?.id ?? 0
        var more: IconButton!
        more = IconButton("ellipsis", "More", size: 14) { Menus.user(u, guild: g, voice: nil).popUp(positioning: nil, at: CGPoint(x: 0, y: 26), in: more) }
        b.append(more)
        stack.addArrangedSubview(NSStackView(views: b))
    }

    private func load() {
        var q = ["with_mutual_guilds": "true", "with_mutual_friends_count": "true"]
        if let guild { q["guild_id"] = String(guild.id) }
        API.shared.get("/users/\(user.id)/profile", q) { [weak self] r in self?.fill(r.json) }
    }

    private func fill(_ j: JSON) {
        let s = Store.shared
        let p = j["user_profile"]
        if let c = p["accent_color"].uint.flatMap({ Theme.color(UInt32(truncatingIfNeeded: $0)) }) { banner.layer!.backgroundColor = c.cgColor }
        if let h = ImageHash(j["user"]["banner"].string ?? p["banner"].string) { bannerPicture.show(CDN.banner(user, h), pixels: 620) }
        if let t = p["pronouns"].string, !t.isEmpty { stack.addArrangedSubview(text(t, secondary: true)) }
        if let b = j["guild_member_profile"]["bio"].string.flatMap({ $0.isEmpty ? nil : $0 }) ?? p["bio"].string, !b.isEmpty {
            heading("About")
            stack.addArrangedSubview(text(Markdown.plain(b, s, guild: guild?.id ?? 0)))
        }
        if let g = guild, let m = g.members[user.id] {
            let roles = m.roles.compactMap { g.role($0) }.sorted { $0.position > $1.position }
            if !roles.isEmpty { heading("Roles"); stack.addArrangedSubview(RoleChips(roles, width: 278)) }
        }
        heading("Member since")
        let joined = guild?.members[user.id]?.joined.map { " · here since " + $0.formatted(date: .abbreviated, time: .omitted) } ?? ""
        stack.addArrangedSubview(text(user.id.date.formatted(date: .abbreviated, time: .omitted) + joined))
        let servers = j["mutual_guilds"].compactMap { s.guilds[$0["id"].id] }
        let friends = j["mutual_friends_count"].int ?? 0
        if user.id != s.me.id, !servers.isEmpty || friends > 0 {
            heading("In common")
            let names = servers.prefix(4).map(\.name).joined(separator: ", ") + (servers.count > 4 ? " and \(servers.count - 4) more" : "")
            stack.addArrangedSubview(text([names, friends > 0 ? "\(friends) friends" : ""].filter { !$0.isEmpty }.joined(separator: " · ")))
        }
        if user.id != s.me.id {
            heading("Note")
            note.placeholderString = "Only you can see this"
            note.font = Theme.font(-1)
            note.target = self
            note.action = #selector(saveNote)
            note.cell?.sendsActionOnEndEditing = true
            stack.addArrangedSubview(note)
            note.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            API.shared.get("/users/@me/notes/\(user.id)") { [weak self] r in if let n = r.json["note"].string { self?.note.stringValue = n } }
        }
    }

    @objc private func saveNote() { API.shared.put("/users/@me/notes/\(user.id)", ["note": note.stringValue]) }
}

private final class RoleChips: NSView {
    private var chips: [(CGRect, Role)] = []
    init(_ roles: [Role], width: CGFloat) {
        super.init(frame: .zero)
        var x: CGFloat = 0, y: CGFloat = 0
        for r in roles.prefix(30) {
            let w = min(width, ceil(r.name.size(Theme.font(-2.5, .medium)).width) + 28)
            if x + w > width { x = 0; y += 24 }
            chips.append((CGRect(x: x, y: y, width: w, height: 20), r))
            x += w + 5
        }
        heightAnchor.constraint(equalToConstant: y + 20).isActive = true
        widthAnchor.constraint(equalToConstant: width).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func draw(_ d: NSRect) {
        for (r, role) in chips {
            Theme.fill.setFill()
            NSBezierPath(roundedRect: r, xRadius: 10, yRadius: 10).fill()
            (Theme.color(role.color) ?? Theme.tertiary).setFill()
            NSBezierPath(ovalIn: CGRect(x: r.minX + 7, y: r.midY - 4, width: 8, height: 8)).fill()
            role.name.draw(in: CGRect(x: r.minX + 20, y: r.minY + 2, width: r.width - 26, height: 16), Theme.font(-2.5, .medium), Theme.text)
        }
    }
}
