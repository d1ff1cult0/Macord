import AppKit

/// Context menus for channels, servers and people.
enum Menus {
    private static var s: Store { .shared }

    private static func muting(_ muted: Bool, _ set: @escaping (Bool, TimeInterval?) -> Void) -> NSMenuItem {
        if muted { return MenuItem("Unmute", "bell") { set(false, nil) } }
        return MenuItem("Mute", "bell.slash", submenu: [("For 15 Minutes", 900.0), ("For 1 Hour", 3600), ("For 8 Hours", 28800), ("For 24 Hours", 86400)].map { t, d in MenuItem(t) { set(true, d) } } + [MenuItem("Until I Turn It Back On") { set(true, nil) }])
    }

    static func channel(_ c: Channel) -> NSMenu {
        var items: [NSMenuItem?] = []
        if s.isUnread(c) || s.mentions(c) > 0 { items += [MenuItem("Mark as Read", "checkmark") { s.acknowledge(c) }, .separator()] }
        if c.type == .dm, let u = c.recipients.first.flatMap(s.user) {
            items += [MenuItem("Profile", "person.crop.circle") { Navigator.shared?.profile(u, from: nil) }, MenuItem("Call", "phone") { Voice.shared.join(c, ring: true) }, .separator()]
        }
        if c.type == .group {
            items += [MenuItem("Call", "phone") { Voice.shared.join(c, ring: true) },
                      MenuItem("Rename Group…", "pencil") { Alert.ask("Rename group", value: c.name, button: "Save") { API.shared.patch("/channels/\(c.id)", ["name": $0]) } },
                      MenuItem("Add People…", "person.badge.plus") { QuickSwitcher.show(title: "Add to group", people: true) { dm in if let u = dm.recipients.first { API.shared.put("/channels/\(c.id)/recipients/\(u)", nil) { if !$0.ok { Alert.show("Couldn't add them", $0.problem) } } } } }, .separator()]
        }
        items.append(muting(s.isMuted(c)) { s.mute(c, $0, for: $1) })
        if c.guildID != 0, !c.type.isVoice {
            let own = s.guildSettings[c.guildID]?.overrides[c.id]?.level ?? 3
            items.append(MenuItem("Notify Me About", "bell.badge", submenu: [("Use Default", UInt8(3)), ("All Messages", 0), ("Only Mentions", 1), ("Nothing", 2)].map { t, l in MenuItem(t, on: own == l) { s.setLevel(c, l) } }))
        }
        if c.type.isThread {
            let joined = c.thread?.joined ?? false
            items += [.separator(), MenuItem(joined ? "Leave Thread" : "Join Thread", joined ? "minus.circle" : "plus.circle") { joined ? Actions.leaveThread(c) : Actions.joinThread(c) }]
            if s.can(Permission.manageThreads, in: c) || c.ownerID == s.me.id {
                items.append(MenuItem(c.thread?.archived ?? false ? "Reopen Thread" : "Close Thread", "archivebox") { API.shared.patch("/channels/\(c.id)", ["archived": !(c.thread?.archived ?? false)]) { if !$0.ok { Alert.show("That didn't work", $0.problem) } } })
                items.append(MenuItem("Rename Thread…", "pencil") { rename(c) })
            }
        } else if c.guildID != 0 {
            items.append(.separator())
            if s.can(Permission.invite, in: c) { items.append(MenuItem("Copy Invite Link", "person.badge.plus") { Actions.createInvite(c) { Actions.copy($0); Alert.show("Invite copied", "\($0)\nIt works for 7 days.") } }) }
            if s.can(Permission.manageChannels, in: c) { items += [MenuItem("Edit Channel…", "slider.horizontal.3") { ChannelEditor(c).present(in: nil) }] }
            if s.can(Permission.manageRoles, in: c) { items.append(MenuItem("Permissions…", "lock") { ChannelRights(c)?.present(in: nil) }) }
            if s.can(Permission.manageChannels, in: c) { items.append(delete(c)) }
        }
        items += [.separator(), MenuItem("Copy Link", "link") { Actions.copy("https://discord.com/channels/\(c.guildID == 0 ? "@me" : String(c.guildID))/\(c.id)") }, MenuItem("Copy Channel ID", "number") { Actions.copy(String(c.id)) }]
        if c.type.isPrivate {
            items += [.separator(), MenuItem(c.type == .group ? "Leave Group…" : "Close Conversation", "xmark", danger: c.type == .group) {
                if c.type == .group { Alert.confirm("Leave this group?", "You'll need a new invitation to come back.", "Leave") { Actions.close(c) } } else { Actions.close(c) }
            }]
        }
        return .of(items)
    }

    private static func rename(_ c: Channel) { Alert.ask("Rename", value: c.name, button: "Save") { API.shared.patch("/channels/\(c.id)", ["name": $0]) { if !$0.ok { Alert.show("Couldn't rename it", $0.problem) } } } }
    private static func delete(_ c: Channel) -> NSMenuItem {
        MenuItem("Delete \(c.type == .category ? "Category" : "Channel")…", "trash", danger: true) { Alert.confirm("Delete “\(c.name)”?", "This deletes it for everyone and can't be undone.", "Delete") { API.shared.delete("/channels/\(c.id)") { if !$0.ok { Alert.show("Couldn't delete it", $0.problem) } } } }
    }

    static func category(_ c: Channel) -> NSMenu {
        let inside = s.guilds[c.guildID]?.channels.filter { $0.parentID == c.id && s.isVisible($0) } ?? []
        var items: [NSMenuItem?] = [MenuItem("Mark as Read", "checkmark") { s.acknowledge(all: inside) }, muting(s.isMuted(c)) { s.mute(c, $0, for: $1) }]
        if s.can(Permission.manageChannels, in: c) { items += [.separator(), MenuItem("New Channel…", "plus") { ChannelEditor(new: c.guildID, in: c.id).present(in: nil) }, MenuItem("Rename…", "pencil") { rename(c) }, s.can(Permission.manageRoles, in: c) ? MenuItem("Permissions…", "lock") { ChannelRights(c)?.present(in: nil) } : nil, delete(c)] }
        items += [.separator(), MenuItem("Copy Category ID", "number") { Actions.copy(String(c.id)) }]
        return .of(items)
    }

    static func guild(_ g: Guild) -> NSMenu {
        let p = s.permissions(g)
        let set = s.guildSettings[g.id]
        let level = set?.base.level == 3 || set == nil ? g.defaultLevel : set!.base.level
        let invitable = g.channels.first { $0.type == .text && s.isVisible($0) && s.can(Permission.invite, in: $0) }
        var items: [NSMenuItem?] = [MenuItem("Mark as Read", "checkmark") { s.acknowledge(all: g.channels + g.threads) }, .separator()]
        if let c = invitable { items.append(MenuItem("Invite People", "person.badge.plus") { Actions.createInvite(c) { Actions.copy($0); Alert.show("Invite copied", "\($0)\nIt works for 7 days.") } }) }
        items.append(muting(s.isMuted(guild: g.id)) { s.mute(guild: g.id, $0, for: $1) })
        items.append(MenuItem("Notify Me About", "bell.badge", submenu: [("All Messages", UInt8(0)), ("Only Mentions", 1), ("Nothing", 2)].map { t, l in MenuItem(t, on: level == l) { s.setGuild(g.id, level: l) } } + [.separator(),
            MenuItem("Ignore @everyone and @here", on: set?.suppressEveryone ?? false) { s.setGuild(g.id, suppressEveryone: !(set?.suppressEveryone ?? false)) },
            MenuItem("Ignore Role Mentions", on: set?.suppressRoles ?? false) { s.setGuild(g.id, suppressRoles: !(set?.suppressRoles ?? false)) }]))
        items.append(MenuItem("Hide Muted Channels", on: set?.hideMuted ?? false) { s.setGuild(g.id, hideMuted: !(set?.hideMuted ?? false)) })
        if (set?.base.flags ?? 0) & (1 << 14) != 0 { items.append(MenuItem("Show All Channels", "list.bullet") { s.setGuild(g.id, showAllChannels: true) }) }
        items.append(.separator())
        if p & Permission.changeNickname != 0 {
            items.append(MenuItem("Change Nickname…", "person.text.rectangle") { Alert.ask("Your nickname in \(g.name)", "Leave it empty to use your own name.", value: g.members[s.me.id]?.nick ?? "", button: "Save") { API.shared.patch("/guilds/\(g.id)/members/@me", ["nick": $0]) { if !$0.ok { Alert.show("Couldn't change your nickname", $0.problem) } } } })
        }
        if p & Permission.manageChannels != 0 { items += [MenuItem("New Channel…", "plus") { ChannelEditor(new: g.id, in: 0).present(in: nil) }, MenuItem("New Category…", "folder.badge.plus") { Alert.ask("New category", placeholder: "Name", button: "Create") { API.shared.post("/guilds/\(g.id)/channels", ["name": $0, "type": 4] as [String: Any]) { if !$0.ok { Alert.show("Couldn't create it", $0.problem) } } } }] }
        if ServerSettings.available(g) { items.append(MenuItem("Server Settings…", "gearshape") { ServerSettings.show(g) }) }
        items += [.separator(), MenuItem("Copy Server ID", "number") { Actions.copy(String(g.id)) }]
        if g.ownerID != s.me.id { items += [.separator(), MenuItem("Leave Server…", "rectangle.portrait.and.arrow.right", danger: true) { Alert.confirm("Leave \(g.name)?", "You'll need an invite to come back.", "Leave") { Actions.leave(g) } }] }
        return .of(items)
    }

    static func user(_ u: User, guild gid: Snowflake, voice: Channel?) -> NSMenu {
        let g = s.guilds[gid], me = u.id == s.me.id
        var items: [NSMenuItem?] = [MenuItem("Profile", "person.crop.circle") { Navigator.shared?.profile(u, from: nil) }]
        if !me {
            items += [MenuItem("Message", "bubble.left") { Actions.openDM(u.id) { Navigator.shared?.open($0) } }, MenuItem("Call", "phone") { Actions.openDM(u.id) { Navigator.shared?.open($0); Voice.shared.join($0, ring: true) } }]
        }
        items.append(MenuItem("Mention", "at") { Navigator.shared?.chat.composer.insert("@" + s.name(u, in: gid), markup: "<@\(u.id)>", replacing: Navigator.shared!.chat.composer.text.selectedRange()) })
        if voice != nil, !me {
            let v = Voice.shared
            items += [.separator(), MenuItem("Mute for Me", "speaker.slash", on: v.volume(of: u.id) == 0) { v.setVolume(v.volume(of: u.id) == 0 ? 1 : 0, for: u.id) }, VolumeItem(u.id)]
        }
        if !me {
            items.append(.separator())
            switch s.relationships[u.id] ?? .none {
            case .friend:
                items.append(MenuItem("Nickname Only You See…", "pencil") { Alert.ask("Nickname for \(u.name)", "Only you see this.", value: s.nicknames[u.id] ?? "", button: "Save") { API.shared.patch("/users/@me/relationships/\(u.id)", ["nickname": $0]) } })
                items.append(MenuItem("Remove Friend…", "person.badge.minus") { Alert.confirm("Remove \(u.name) as a friend?", "", "Remove") { Actions.unfriend(u.id) } })
            case .incoming: items += [MenuItem("Accept Friend Request", "person.badge.plus") { Actions.befriend(u.id) }, MenuItem("Ignore Friend Request", "xmark") { Actions.unfriend(u.id) }]
            case .outgoing: items.append(MenuItem("Cancel Friend Request", "xmark") { Actions.unfriend(u.id) })
            case .blocked: break
            default: if !u.isBot { items.append(MenuItem("Add Friend", "person.badge.plus") { Actions.befriend(u.id) }) }
            }
            items.append(s.isBlocked(u.id) ? MenuItem("Unblock", "hand.raised.slash") { Actions.unfriend(u.id) } : MenuItem("Block…", "hand.raised", danger: true) { Alert.confirm("Block \(u.name)?", "They can't message you, and you won't see their messages.", "Block") { Actions.block(u.id) } })
        }
        if let c = Navigator.shared?.channel { let apps = Commands.contextMenu(type: 2, target: u.id, in: c); if !apps.isEmpty { items.append(MenuItem("Apps", "square.grid.2x2", submenu: apps)) } }
        if let g, !me { items += [.separator()] + moderation(g, u, voice) }
        items += [.separator(), MenuItem("Copy Username", "doc.on.doc") { Actions.copy(u.tag) }, MenuItem("Copy User ID", "number") { Actions.copy(String(u.id)) }]
        return .of(items)
    }

    private static func moderation(_ g: Guild, _ u: User, _ voice: Channel?) -> [NSMenuItem?] {
        let p = s.permissions(g)
        var items: [NSMenuItem?] = []
        let top = { (id: Snowflake) in g.ownerID == id ? Int32.max : g.members[id]?.roles.compactMap { g.role($0)?.position }.max() ?? 0 }
        let mine = top(s.me.id)
        guard mine > top(u.id) else { return [] }
        let held = g.members[u.id]?.roles ?? []
        if p & Permission.manageNicknames != 0 { items.append(MenuItem("Change Nickname…", "person.text.rectangle") { Alert.ask("Nickname for \(u.name)", value: g.members[u.id]?.nick ?? "", button: "Save") { Actions.moderate(g, u.id, ["nick": $0]) } }) }
        if p & Permission.manageRoles != 0 {
            let roles = g.roles.filter { $0.id != g.id && !$0.managed && $0.position < mine }
            if !roles.isEmpty { items.append(MenuItem("Roles", "person.2.badge.gearshape", submenu: roles.map { r in MenuItem(r.name, on: held.contains(r.id)) { let path = "/guilds/\(g.id)/members/\(u.id)/roles/\(r.id)"; if held.contains(r.id) { API.shared.delete(path) } else { API.shared.put(path, nil) } } })) }
        }
        if let c = voice, c.type == .stage, let v = g.voice[u.id], s.can(Permission.muteMembers, in: c) {
            items.append(v.suppress ? MenuItem("Invite to Speak", "mic") { Actions.stage(g, c, u.id, speaks: true) } : MenuItem("Move to Audience", "person.wave.2") { Actions.stage(g, c, u.id, speaks: false) })
        }
        if voice != nil, let v = g.voice[u.id] {
            if p & Permission.muteMembers != 0 { items.append(MenuItem(v.mute ? "Unmute in Server" : "Mute in Server", "mic.slash") { Actions.moderate(g, u.id, ["mute": !v.mute]) }) }
            if p & Permission.deafenMembers != 0 { items.append(MenuItem(v.deaf ? "Undeafen in Server" : "Deafen in Server", "speaker.slash") { Actions.moderate(g, u.id, ["deaf": !v.deaf]) }) }
            if p & Permission.moveMembers != 0 {
                items.append(MenuItem("Move To", "arrow.right", submenu: g.channels.filter { $0.type.isVoice && s.isVisible($0) && $0.id != v.channelID }.map { c in MenuItem(c.name) { Actions.moderate(g, u.id, ["channel_id": String(c.id)]) } }))
                items.append(MenuItem("Disconnect", "phone.down") { Actions.moderate(g, u.id, ["channel_id": NSNull()]) })
            }
        }
        if p & Permission.moderate != 0 {
            let out = g.members[u.id]?.timeoutUntil.map { $0 > Date() } ?? false
            let f = ISO8601DateFormatter()
            items.append(out ? MenuItem("End Timeout", "clock.badge.xmark") { Actions.moderate(g, u.id, ["communication_disabled_until": NSNull()]) } : MenuItem("Time Out", "clock.badge.exclamationmark", submenu: [("60 Seconds", 60.0), ("5 Minutes", 300), ("1 Hour", 3600), ("1 Day", 86400), ("1 Week", 604800)].map { t, d in MenuItem(t) { Actions.moderate(g, u.id, ["communication_disabled_until": f.string(from: Date() + d)]) } }))
        }
        if p & Permission.kick != 0 { items.append(MenuItem("Kick…", "figure.walk.departure", danger: true) { Alert.confirm("Kick \(u.name)?", "They can come back with an invite.", "Kick") { Actions.kick(g, u.id) } }) }
        if p & Permission.ban != 0 { items.append(MenuItem("Ban…", "nosign", danger: true) { Alert.confirm("Ban \(u.name)?", "They can't come back until someone unbans them.", "Ban") { Actions.ban(g, u.id) } }) }
        return items
    }

    final class VolumeItem: NSMenuItem {
        private let id: Snowflake
        init(_ id: Snowflake) {
            self.id = id
            super.init(title: "", action: nil, keyEquivalent: "")
            let s = NSSlider(value: Double(Voice.shared.volume(of: id)), minValue: 0, maxValue: 2, target: self, action: #selector(moved))
            s.frame = CGRect(x: 22, y: 4, width: 170, height: 22)
            let v = NSView(frame: CGRect(x: 0, y: 0, width: 210, height: 30))
            v.addSubview(s)
            view = v
        }
        required init(coder: NSCoder) { fatalError() }
        @objc private func moved(_ s: NSSlider) { Voice.shared.setVolume(s.floatValue, for: id) }
    }
}

/// Makes a channel or changes one.
final class ChannelEditor: SheetController {
    private let channel: Channel?
    private let guild: Snowflake, category: Snowflake
    private var name: NSTextField!, topic: NSTextField!
    private let kind = NSPopUpButton(), slow = NSPopUpButton()
    private let nsfw = NSButton(checkboxWithTitle: "Age-restricted", target: nil, action: nil)
    private static let kinds: [(String, Int)] = [("Text", 0), ("Voice", 2), ("Forum", 15), ("Announcement", 5), ("Stage", 13)]
    private static let slows = [0, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600, 7200, 21600]

    init(_ c: Channel) { channel = c; guild = c.guildID; category = c.parentID; super.init("Edit channel", confirm: "Save") }
    init(new g: Snowflake, in p: Snowflake) { channel = nil; guild = g; category = p; super.init("New channel", confirm: "Create") }
    required init?(coder: NSCoder) { fatalError() }

    override func build() {
        name = field("Name", channel?.name ?? "")
        topic = field("What is this channel for?", channel?.topic ?? "")
        add(label("Name")); add(name)
        if channel == nil { kind.addItems(withTitles: ChannelEditor.kinds.map(\.0)); add(label("Type")); add(kind, fill: false) }
        if !(channel?.type.isVoice ?? false) { add(label("Topic")); add(topic) }
        if let c = channel {
            slow.addItems(withTitles: ChannelEditor.slows.map { $0 == 0 ? "Off" : Theme.duration(Double($0)) })
            slow.selectItem(at: ChannelEditor.slows.firstIndex(of: Int(c.slowmode)) ?? 0)
            nsfw.state = c.nsfw ? .on : .off
            add(NSStackView(views: [label("Slow mode"), slow, NSView(), nsfw]))
        }
    }

    override func submit() {
        let n = name.stringValue.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { NSSound.beep(); return }
        var body: [String: Any] = ["name": n]
        if !topic.stringValue.isEmpty || channel?.topic != nil { body["topic"] = topic.stringValue }
        let done: API.Handler = { if !$0.ok { Alert.show("That didn't work", $0.problem) } }
        if let c = channel {
            body["nsfw"] = nsfw.state == .on
            body["rate_limit_per_user"] = ChannelEditor.slows[max(0, slow.indexOfSelectedItem)]
            API.shared.patch("/channels/\(c.id)", body, done)
        } else {
            body["type"] = ChannelEditor.kinds[kind.indexOfSelectedItem].1
            if category != 0 { body["parent_id"] = String(category) }
            API.shared.post("/guilds/\(guild)/channels", body, done)
        }
        close()
    }
}
