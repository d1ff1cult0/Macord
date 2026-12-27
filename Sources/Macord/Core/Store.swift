import Foundation

enum Permission {
    static let invite: UInt64 = 1 << 0, kick: UInt64 = 1 << 1, ban: UInt64 = 1 << 2, administrator: UInt64 = 1 << 3
    static let manageChannels: UInt64 = 1 << 4, manageGuild: UInt64 = 1 << 5, addReactions: UInt64 = 1 << 6, stream: UInt64 = 1 << 9
    static let view: UInt64 = 1 << 10, send: UInt64 = 1 << 11, manageMessages: UInt64 = 1 << 13, embed: UInt64 = 1 << 14
    static let attach: UInt64 = 1 << 15, history: UInt64 = 1 << 16, everyone: UInt64 = 1 << 17, externalEmoji: UInt64 = 1 << 18, askToSpeak: UInt64 = 1 << 32
    static let connect: UInt64 = 1 << 20, speak: UInt64 = 1 << 21, muteMembers: UInt64 = 1 << 22, deafenMembers: UInt64 = 1 << 23
    static let moveMembers: UInt64 = 1 << 24, changeNickname: UInt64 = 1 << 26, manageNicknames: UInt64 = 1 << 27, manageRoles: UInt64 = 1 << 28
    static let manageThreads: UInt64 = 1 << 34, publicThreads: UInt64 = 1 << 35, sendInThreads: UInt64 = 1 << 38, moderate: UInt64 = 1 << 40
    static let voiceMessages: UInt64 = 1 << 46, polls: UInt64 = 1 << 49, pin: UInt64 = 1 << 51
    static let viewAuditLog: UInt64 = 1 << 7, manageExpressions: UInt64 = 1 << 30, createExpressions: UInt64 = 1 << 43, soundboard: UInt64 = 1 << 42
    /// What it takes to run a stage.
    static let stage = manageChannels | muteMembers | moveMembers
    static let all = UInt64.max
}

/// What changed. Views subscribe and redraw only what they show.
enum Change {
    case ready
    case connection
    case guilds
    case guild(Snowflake)
    case channel(Snowflake)
    case unread(channel: Snowflake, guild: Snowflake)
    case messages(Snowflake, MessageChange)
    case typing(Snowflake)
    case presence(Snowflake)
    case members(guild: Snowflake)
    case voice(guild: Snowflake)
    case call(Snowflake)
    case privateChannels
    case relationships
    case me
    case notificationSettings(Snowflake)
}

enum MessageChange {
    case loaded
    case inserted(Message)
    case updated(Snowflake)
    case replaced(old: Snowflake, new: Message)
    case removed([Snowflake])
    case failed(String)
}

/// The messages currently held for one channel.
final class MessageLog {
    var messages: [Message] = []
    var loaded = false
    var loading = false
    var hasOlder = true
    var hasNewer = false
    /// The newest message that had been read when the channel was opened.
    var newMarker: Snowflake = 0

    func index(_ id: Snowflake) -> Int? {
        var lo = 0, hi = messages.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if messages[mid].id < id { lo = mid + 1 } else { hi = mid }
        }
        if lo < messages.count, messages[lo].id == id { return lo }
        return messages.firstIndex { $0.id == id }
    }
}

/// The member sidebar's list, as the gateway streams it.
final class MemberList {
    enum Item { case group(id: String, count: Int), member(Snowflake) }
    var id = ""
    var items: [Item?] = []
    var groups: [(id: String, count: Int)] = []
    var online = 0
    var total = 0

    /// Whether names are missing in these ranges.
    func isMissing(_ ranges: [[Int]]) -> Bool {
        let rows = groups.reduce(0) { $0 + $1.count + 1 }
        return ranges.contains { r in r[0] < rows && (r[0]...min(r[1], rows - 1)).contains { (items[safe: $0] ?? nil) == nil } }
    }

    /// Discord names a list after who can see the channel: "everyone", or a hash of the exceptions.
    static func id(of c: Channel, in g: Guild) -> String {
        let base = g.role(g.id)?.permissions ?? 0, own = c.overwrites.first { $0.id == g.id }
        let everyone = base & Permission.administrator != 0 || (base & ~(own?.deny ?? 0) | (own?.allow ?? 0)) & Permission.view != 0
        if everyone { return "everyone" }
        let parts = c.overwrites.compactMap { o -> String? in o.allow & Permission.view != 0 ? "allow:\(o.id)" : o.deny & Permission.view != 0 ? "deny:\(o.id)" : nil }
        return String(murmur(parts.sorted().joined(separator: ",")))
    }

    /// MurmurHash3, the 32-bit version.
    static func murmur(_ s: String) -> UInt32 {
        let d = Array(s.utf8)
        var h: UInt32 = 0
        func mix(_ k: UInt32) -> UInt32 { let a = k &* 0xCC9E2D51; return (a << 15 | a >> 17) &* 0x1B873593 }
        var i = 0
        while i + 4 <= d.count {
            h ^= mix(UInt32(d[i]) | UInt32(d[i + 1]) << 8 | UInt32(d[i + 2]) << 16 | UInt32(d[i + 3]) << 24)
            h = (h << 13 | h >> 19) &* 5 &+ 0xE6546B64
            i += 4
        }
        var k: UInt32 = 0
        for j in (i..<d.count).reversed() { k = k << 8 | UInt32(d[j]) }
        if i < d.count { h ^= mix(k) }
        h ^= UInt32(d.count)
        h = (h ^ h >> 16) &* 0x85EBCA6B
        h = (h ^ h >> 13) &* 0xC2B2AE35
        return h ^ h >> 16
    }
}

final class Store {
    static let shared = Store()

    let gateway = Gateway()
    private(set) var connection: Gateway.State = .idle
    private(set) var isReady = false

    private(set) var me: User!
    var premium = 0
    private(set) var users: [Snowflake: User] = [:]
    private(set) var guilds: [Snowflake: Guild] = [:]
    /// Every channel and thread by ID.
    private(set) var channels: [Snowflake: Channel] = [:]
    private(set) var privateChannels: [Channel] = []
    private(set) var folders: [GuildFolder] = []
    private(set) var relationships: [Snowflake: RelationshipType] = [:]
    private(set) var nicknames: [Snowflake: String] = [:]
    private(set) var presences: [Snowflake: Presence] = [:]
    private(set) var readStates: [Snowflake: ReadState] = [:]
    private(set) var guildSettings: [Snowflake: GuildSettings] = [:]
    private(set) var calls: [Snowflake: Call] = [:]
    private(set) var typing: [Snowflake: [Snowflake: Date]] = [:]
    private(set) var logs: [Snowflake: MessageLog] = [:]
    private var logOrder: [Snowflake] = []
    private(set) var memberLists: [Snowflake: [String: MemberList]] = [:]
    private var settingsProto: [ProtoField] = []
    private(set) var status: Status = .online
    private(set) var customStatus: (text: String, emoji: Emoji?)?
    private(set) var sessionID = ""

    let unknownUser: User = { let u = User(.null); u.username = "Unknown User"; return u }()

    /// The channel on screen, or 0.
    var openChannel: Snowflake = 0
    /// True while the main window is key and scrolled to the newest message.
    var isReading: () -> Bool = { false }
    var onNotify: ((Message, Channel) -> Void)?
    var onVoiceEvent: ((String, JSON) -> Void)?
    var onInteraction: ((String, JSON) -> Void)?
    var onLoggedOut: ((String) -> Void)?

    // MARK: Observing

    private struct Observer { weak var owner: AnyObject?; let handler: (Change) -> Void }
    private var observers: [Observer] = []

    func observe(_ owner: AnyObject, _ handler: @escaping (Change) -> Void) {
        observers.removeAll { $0.owner == nil }
        observers.append(Observer(owner: owner, handler: handler))
    }

    func emit(_ c: Change) {
        for o in observers where o.owner != nil { o.handler(c) }
    }

    // MARK: Connecting

    private init() {
        gateway.onState = { [unowned self] s in connection = s; emit(.connection) }
        gateway.onAuthenticationFailed = { [unowned self] in logOut(revoke: false, because: "Discord ended this login (4004). It does that to apps other than its own. Trying again and again can get you logged out elsewhere too.") }
        gateway.presence = { [unowned self] in presencePayload() }
        gateway.onEvent = { [unowned self] name, d in
            if name == "READY" {
                let s = Snapshot(d)
                DispatchQueue.main.async { self.apply(s) }
            } else {
                DispatchQueue.main.async { self.handle(name, d) }
            }
        }
        API.shared.onUnauthorized = { [unowned self] why in logOut(revoke: false, because: why) }
    }

    func logIn(token: String) {
        API.shared.token = token
        gateway.connect(token: token)
    }

    func logOut(revoke: Bool, because why: String = "You're logged out.") {
        guard API.shared.token != nil else { return }
        if revoke { API.shared.post("/auth/logout", ["provider": NSNull(), "voip_provider": NSNull()]) }
        API.shared.token = nil
        Keychain.token = nil
        gateway.disconnect()
        isReady = false
        apply(Snapshot(.null), announce: false)
        logs = [:]; logOrder = []; presences = [:]; calls = [:]; typing = [:]; memberLists = [:]
        onLoggedOut?(why)
    }

    /// Everything READY carries, built off the main thread and swapped in at once.
    private final class Snapshot {
        var me: User?
        var users: [Snowflake: User] = [:]
        var guilds: [Snowflake: Guild] = [:]
        var guildOrder: [Snowflake] = []
        var privateChannels: [Channel] = []
        var relationships: [Snowflake: RelationshipType] = [:]
        var nicknames: [Snowflake: String] = [:]
        var readStates: [Snowflake: ReadState] = [:]
        var guildSettings: [Snowflake: GuildSettings] = [:]
        var proto: [ProtoField] = []
        var premium = 0
        var sessionID = ""
        var token: String?

        init(_ d: JSON) {
            guard d.exists else { return }
            let mine = User(d["user"])
            me = mine
            premium = d["user"]["premium_type"].int ?? 0
            sessionID = d["session_id"].text
            token = d["auth_token"].string
            users[mine.id] = mine
            for u in d["users"] where users[u["id"].id] == nil { let user = User(u); users[user.id] = user }

            var order: [Guild] = []
            for g in d["guilds"] {
                let guild = Guild(g)
                guilds[guild.id] = guild
                guildOrder.append(guild.id)
                order.append(guild)
            }
            for (i, list) in d["merged_members"].enumerated() where i < order.count {
                for m in list { order[i].members[m["user_id"].id] = Member(m) }
            }
            for c in d["private_channels"] {
                for r in c["recipients"] where users[r["id"].id] == nil { let u = User(r); users[u.id] = u }
                privateChannels.append(Channel(c))
            }
            for r in d["relationships"] {
                let id = r["user_id"].exists ? r["user_id"].id : r["user"]["id"].id
                relationships[id] = RelationshipType(rawValue: UInt8(truncatingIfNeeded: r["type"].uint ?? 0)) ?? RelationshipType.none
                if let n = r["nickname"].string { nicknames[id] = n }
                if r["user"].exists, users[id] == nil { users[id] = User(r["user"]) }
            }
            let states = d["read_state"]["entries"].isArray ? d["read_state"]["entries"] : d["read_state"]
            for r in states where (r["read_state_type"].int ?? 0) == 0 {
                readStates[r["id"].id] = ReadState(lastRead: r["last_message_id"].id, mentions: Int32(truncatingIfNeeded: r["mention_count"].int ?? 0))
            }
            let settings = d["user_guild_settings"]["entries"].isArray ? d["user_guild_settings"]["entries"] : d["user_guild_settings"]
            for s in settings { guildSettings[s["guild_id"].id] = GuildSettings(s) }
            if let b = d["user_settings_proto"].string, let data = Data(base64Encoded: b) { proto = ProtoField.parse(data) }
        }
    }

    private func apply(_ s: Snapshot, announce: Bool = true) {
        me = s.me
        premium = s.premium
        sessionID = s.sessionID
        users = s.users
        guilds = s.guilds
        privateChannels = s.privateChannels
        relationships = s.relationships
        nicknames = s.nicknames
        readStates = s.readStates
        guildSettings = s.guildSettings
        settingsProto = s.proto
        presences = [:]
        calls = [:]
        memberLists = [:]
        subscribed = (0, 0, [])
        channels = [:]
        for g in guilds.values { index(g) }
        for c in privateChannels { channels[c.id] = c }
        if let t = s.token {
            Macord.log.notice("Discord renewed the login")
            API.shared.token = t
            Keychain.token = t
            gateway.renew(token: t)
        }
        readSettings()
        sortPrivateChannels()
        guard announce else { return }
        // Cached messages may have gaps after a fresh session.
        for (id, log) in logs where id != openChannel { log.messages = []; log.loaded = false }
        isReady = true
        emit(.ready)
        if openChannel != 0 { reload(openChannel) }
        Memory.trim()
    }

    private func index(_ g: Guild) {
        for c in g.channels { channels[c.id] = c }
        for t in g.threads { channels[t.id] = t }
    }

    // MARK: Settings blob

    private func readSettings() {
        let status = settingsProto.sub(11)
        if let s = status.sub(1).first(1)?.string { self.status = Status(s) }
        if self.status == .offline { self.status = .online }
        let custom = status.sub(2)
        if !custom.isEmpty, custom.first(4).map({ $0.varint == 0 || Date(timeIntervalSince1970: Double($0.varint) / 1000) > Date() }) ?? true {
            let emojiID = custom.first(2)?.varint ?? 0
            let name = custom.first(3)?.string ?? ""
            customStatus = (custom.first(1)?.string ?? "", emojiID != 0 || !name.isEmpty ? Emoji(id: emojiID, name: name) : nil)
        } else {
            customStatus = nil
        }

        var seen = Set<Snowflake>()
        folders = []
        for f in settingsProto.sub(14) where f.number == 1 {
            let m = f.message
            let ids = ProtoField.fixedList(m, 1).filter { guilds[$0] != nil && seen.insert($0).inserted }
            guard !ids.isEmpty else { continue }
            let id = Int64(bitPattern: m.sub(2).first(1)?.varint ?? 0)
            folders.append(GuildFolder(id: id, name: m.sub(3).first(1)?.string ?? "", color: UInt32(truncatingIfNeeded: m.sub(4).first(1)?.varint ?? 0), guilds: ids))
        }
        // Servers that aren't in the saved order are new: they go on top, newest first.
        let rest = guilds.values.filter { !seen.contains($0.id) }.sorted { $0.id > $1.id }
        folders.insert(contentsOf: rest.map { GuildFolder(id: 0, name: "", color: 0, guilds: [$0.id]) }, at: 0)
    }

    private func saveSettings(_ number: Int, _ fields: [ProtoField]) {
        settingsProto.removeAll { $0.number == number }
        settingsProto.append(.message(number, fields))
        API.shared.patch("/users/@me/settings-proto/1", ["settings": [ProtoField.message(number, fields)].encoded.base64EncodedString()])
    }

    func setStatus(_ s: Status) {
        status = s
        var f = settingsProto.sub(11).filter { $0.number != 1 }
        f.insert(.message(1, [.string(1, s.wire)]), at: 0)
        saveSettings(11, f)
        gateway.send(3, presencePayload())
        emit(.me)
    }

    func setCustomStatus(_ text: String, emoji: Emoji?, until: Date?) {
        var f = settingsProto.sub(11).filter { $0.number != 2 }
        if text.isEmpty && emoji == nil { customStatus = nil } else {
            customStatus = (text, emoji)
            var c: [ProtoField] = [.string(1, text)]
            if let emoji { if emoji.id != 0 { c.append(.fixed(2, emoji.id)) }; c.append(.string(3, emoji.name)) }
            if let until { c.append(.fixed(4, UInt64(until.timeIntervalSince1970 * 1000))) }
            f.append(.message(2, c))
        }
        saveSettings(11, f)
        gateway.send(3, presencePayload())
        emit(.me)
    }

    /// Saves a new server order. Folder contents move with their folder.
    func setFolders(_ new: [GuildFolder]) {
        folders = new.filter { !$0.guilds.isEmpty }
        var fields = settingsProto.sub(14).filter { $0.number != 1 }
        for f in folders {
            var packed = Data()
            for g in f.guilds { withUnsafeBytes(of: g.littleEndian) { packed.append(contentsOf: $0) } }
            var m = [ProtoField(number: 1, wire: 2, data: packed)]
            if f.isFolder {
                m.append(.message(2, [.int(1, UInt64(bitPattern: f.id))]))
                if !f.name.isEmpty { m.append(.message(3, [.string(1, f.name)])) }
                if f.color != 0 { m.append(.message(4, [.int(1, UInt64(f.color))])) }
            }
            fields.append(.message(1, m))
        }
        saveSettings(14, fields)
        emit(.guilds)
    }

    private func presencePayload() -> [String: Any] {
        guard isReady else { return ["status": "unknown", "since": 0, "activities": [Any](), "afk": false] }
        var activities: [Any] = []
        if let c = customStatus {
            var a: [String: Any] = ["name": "Custom Status", "type": 4, "state": c.text]
            if let e = c.emoji { a["emoji"] = ["id": e.id == 0 ? NSNull() : String(e.id) as Any, "name": e.name, "animated": e.animated] as [String: Any] }
            activities.append(a)
        }
        return ["status": status.wire, "since": 0, "activities": activities, "afk": false]
    }

    // MARK: Lookup

    func user(_ id: Snowflake) -> User? { users[id] }

    @discardableResult func intern(_ j: JSON) -> User {
        let id = j["id"].id
        if let u = users[id] { if j["username"].exists { u.update(j) }; return u }
        let u = User(j)
        users[id] = u
        return u
    }

    /// The name to show for someone, honouring server and friend nicknames.
    func name(_ u: User, in guild: Snowflake) -> String {
        if u.isWebhook { return u.name }
        if guild != 0, let n = guilds[guild]?.members[u.id]?.nick { return n }
        return nicknames[u.id] ?? u.name
    }

    func title(_ c: Channel) -> String {
        switch c.type {
        case .dm: return c.recipients.first.flatMap { users[$0] }.map { name($0, in: 0) } ?? "Direct Message"
        case .group:
            if !c.name.isEmpty { return c.name }
            let names = c.recipients.compactMap { users[$0]?.name }
            return names.isEmpty ? "Empty Group" : names.joined(separator: ", ")
        default: return c.name
        }
    }

    func status(of id: Snowflake) -> Status {
        if id == me?.id { return status }
        return presences[id]?.status ?? .offline
    }

    func isBlocked(_ id: Snowflake) -> Bool { relationships[id] == .blocked || relationships[id] == .ignored }

    // MARK: Permissions

    func permissions(_ c: Channel) -> UInt64 {
        if let p = c.cachedPermissions { return p }
        guard c.guildID != 0, let g = guilds[c.guildID] else { return Permission.all }
        let p = c.type.isThread ? channels[c.parentID].map { permissions($0) } ?? permissions(me.id, in: g, channel: c) : permissions(me.id, in: g, channel: c)
        c.cachedPermissions = p
        return p
    }

    func permissions(_ g: Guild) -> UInt64 {
        if let p = g.myPermissions { return p }
        let p = permissions(me.id, in: g, channel: nil)
        g.myPermissions = p
        return p
    }

    private func permissions(_ user: Snowflake, in g: Guild, channel: Channel?) -> UInt64 {
        if g.ownerID == user { return Permission.all }
        let held = g.members[user]?.roles ?? []
        var p = g.role(g.id)?.permissions ?? 0
        for r in g.roles where held.contains(r.id) { p |= r.permissions }
        if p & Permission.administrator != 0 { return Permission.all }
        guard let channel else { return p }
        var allow: UInt64 = 0, deny: UInt64 = 0
        if let o = channel.overwrites.first(where: { $0.id == g.id }) { p = p & ~o.deny | o.allow }
        for o in channel.overwrites where !o.isMember && o.id != g.id && held.contains(o.id) { allow |= o.allow; deny |= o.deny }
        p = p & ~deny | allow
        if let o = channel.overwrites.first(where: { $0.isMember && $0.id == user }) { p = p & ~o.deny | o.allow }
        return p
    }

    func can(_ permission: UInt64, in c: Channel) -> Bool { permissions(c) & permission == permission }
    func isVisible(_ c: Channel) -> Bool { c.guildID == 0 || permissions(c) & Permission.view != 0 }

    func canSend(in c: Channel) -> Bool {
        if c.type == .dm, let r = c.recipients.first, relationships[r] == .blocked { return false }
        if c.guildID == 0 { return true }
        if c.type.isThread { return can(Permission.sendInThreads, in: c) && !(c.thread?.locked ?? false && !can(Permission.manageThreads, in: c)) }
        return can(Permission.send, in: c)
    }

    // MARK: Unread and muting

    func isMuted(_ c: Channel) -> Bool {
        let s = guildSettings[c.guildID]
        if s?.overrides[c.id]?.isMuted ?? false { return true }
        if c.parentID != 0 {
            if s?.overrides[c.parentID]?.isMuted ?? false { return true }
            if c.type.isThread, let p = channels[c.parentID], p.parentID != 0, s?.overrides[p.parentID]?.isMuted ?? false { return true }
        }
        return false
    }

    func isMuted(guild: Snowflake) -> Bool { guildSettings[guild]?.base.isMuted ?? false }

    /// 0 everything, 1 mentions only, 2 nothing.
    func level(_ c: Channel) -> UInt8 {
        guard c.guildID != 0 else { return 0 }
        let s = guildSettings[c.guildID]
        for id in [c.id, c.parentID] where id != 0 { if let l = s?.overrides[id]?.level, l != 3 { return l } }
        if let l = s?.base.level, l != 3 { return l }
        return guilds[c.guildID]?.defaultLevel ?? 0
    }

    func isUnread(_ c: Channel) -> Bool {
        guard c.lastMessageID != 0, c.type != .category, !c.type.isVoice else { return false }
        guard let r = readStates[c.id] else {
            // Never opened: treat anything older than joining as read.
            guard c.guildID != 0, !c.type.isThread, let joined = guilds[c.guildID]?.members[me.id]?.joined else { return false }
            return c.lastMessageID > Snowflake.at(joined)
        }
        return c.lastMessageID > r.lastRead
    }

    func mentions(_ c: Channel) -> Int { Int(readStates[c.id]?.mentions ?? 0) }

    /// (unread, mentions) for a whole server.
    func badge(_ g: Guild) -> (Bool, Int) {
        var unread = false, mentions = 0
        let muted = isMuted(guild: g.id)
        for list in [g.channels, g.threads] {
            for c in list {
                let m = self.mentions(c)
                let candidate = !unread && !muted && isUnread(c)
                guard m > 0 || candidate, isVisible(c) else { continue }
                mentions += m
                if candidate, !isMuted(c) { unread = true }
            }
        }
        return (unread, mentions)
    }

    var totalMentions: Int {
        var n = 0
        for (id, r) in readStates where r.mentions > 0 { if let c = channels[id], isVisible(c) { n += Int(r.mentions) } }
        return n + relationships.values.filter { $0 == .incoming }.count
    }

    /// Marks a channel read up to its newest message.
    func acknowledge(_ c: Channel) {
        guard c.lastMessageID != 0, isUnread(c) || mentions(c) > 0 else { return }
        let last = c.lastMessageID
        readStates[c.id] = ReadState(lastRead: last, mentions: 0)
        API.shared.post("/channels/\(c.id)/messages/\(last)/ack", ["token": NSNull(), "last_viewed": Int(Date().timeIntervalSince1970 - 1_420_070_400) / 86400] as [String: Any])
        emit(.unread(channel: c.id, guild: c.guildID))
    }

    func acknowledge(all list: [Channel]) {
        let pending = list.filter { $0.lastMessageID != 0 && (isUnread($0) || mentions($0) > 0) }
        for chunk in stride(from: 0, to: pending.count, by: 100).map({ pending[$0..<min($0 + 100, pending.count)] }) {
            API.shared.post("/read-states/ack-bulk", ["read_states": chunk.map { ["channel_id": String($0.id), "message_id": String($0.lastMessageID), "read_state_type": 0] as [String: Any] }])
        }
        for c in pending {
            readStates[c.id] = ReadState(lastRead: c.lastMessageID, mentions: 0)
            emit(.unread(channel: c.id, guild: c.guildID))
        }
    }

    func markUnread(from m: Message) {
        guard let c = channels[m.channelID] else { return }
        let before = m.id - 1
        let count = logs[c.id]?.messages.filter { $0.id >= m.id && mentionsMe($0) }.count ?? 0
        readStates[c.id] = ReadState(lastRead: before, mentions: Int32(count))
        API.shared.post("/channels/\(c.id)/messages/\(before)/ack", ["manual": true, "mention_count": count] as [String: Any])
        emit(.unread(channel: c.id, guild: c.guildID))
    }

    func mentionsMe(_ m: Message) -> Bool {
        guard let me, m.author.id != me.id else { return false }
        let s = guildSettings[m.guildID != 0 ? m.guildID : channels[m.channelID]?.guildID ?? 0]
        if m.extras?.mentions.contains(me.id) ?? false { return true }
        if m.mentionsEveryone, !(s?.suppressEveryone ?? false) { return true }
        if let roles = m.extras?.mentionRoles, !roles.isEmpty, !(s?.suppressRoles ?? false), let c = channels[m.channelID] {
            return guilds[c.guildID]?.members[me.id]?.roles.contains(where: roles.contains) ?? false
        }
        return false
    }

    // MARK: Notification settings

    private func patchSettings(_ guild: Snowflake, _ body: [String: Any]) {
        API.shared.patch("/users/@me/guilds/\(guild == 0 ? "@me" : String(guild))/settings", body)
        emit(.notificationSettings(guild))
    }

    func mute(_ c: Channel, _ on: Bool, for duration: TimeInterval? = nil) {
        var o = guildSettings[c.guildID, default: GuildSettings()].overrides[c.id] ?? NotificationOverride()
        o.muted = on
        o.muteEnd = on ? duration.map { Date().addingTimeInterval($0) } : nil
        guildSettings[c.guildID, default: GuildSettings()].overrides[c.id] = o
        patchSettings(c.guildID, ["channel_overrides": [String(c.id): ["muted": on, "mute_config": muteConfig(on, duration)]]])
    }

    func mute(guild: Snowflake, _ on: Bool, for duration: TimeInterval? = nil) {
        guildSettings[guild, default: GuildSettings()].base.muted = on
        guildSettings[guild]!.base.muteEnd = on ? duration.map { Date().addingTimeInterval($0) } : nil
        patchSettings(guild, ["muted": on, "mute_config": muteConfig(on, duration)])
    }

    private func muteConfig(_ on: Bool, _ duration: TimeInterval?) -> Any {
        guard on else { return NSNull() }
        guard let duration else { return ["selected_time_window": -1, "end_time": NSNull()] as [String: Any] }
        return ["selected_time_window": Int(duration), "end_time": ISO8601DateFormatter().string(from: Date().addingTimeInterval(duration))] as [String: Any]
    }

    func setLevel(_ c: Channel, _ level: UInt8) {
        guildSettings[c.guildID, default: GuildSettings()].overrides[c.id, default: NotificationOverride()].level = level
        patchSettings(c.guildID, ["channel_overrides": [String(c.id): ["message_notifications": Int(level)]]])
    }

    func setGuild(_ guild: Snowflake, level: UInt8? = nil, suppressEveryone: Bool? = nil, suppressRoles: Bool? = nil, hideMuted: Bool? = nil, showAllChannels: Bool? = nil) {
        var s = guildSettings[guild] ?? GuildSettings()
        var body: [String: Any] = [:]
        if let level { s.base.level = level; body["message_notifications"] = Int(level) }
        if let suppressEveryone { s.suppressEveryone = suppressEveryone; body["suppress_everyone"] = suppressEveryone }
        if let suppressRoles { s.suppressRoles = suppressRoles; body["suppress_roles"] = suppressRoles }
        if let hideMuted { s.hideMuted = hideMuted; body["hide_muted_channels"] = hideMuted }
        if let showAllChannels {
            s.base.flags = s.base.flags & ~(1 << 13 | 1 << 14) | (showAllChannels ? 1 << 13 : 1 << 14)
            body["flags"] = Int(s.base.flags)
        }
        guildSettings[guild] = s
        patchSettings(guild, body)
    }

    func setCollapsed(_ c: Channel, _ on: Bool) {
        guildSettings[c.guildID, default: GuildSettings()].overrides[c.id, default: NotificationOverride()].collapsed = on
        patchSettings(c.guildID, ["channel_overrides": [String(c.id): ["collapsed": on]]])
    }

    // MARK: Channel lists

    /// The rows of a server's sidebar, in Discord's order.
    func sidebar(_ g: Guild) -> [(category: Channel?, channels: [Channel])] {
        let s = guildSettings[g.id]
        let optIn = (s?.base.flags ?? 0) & (1 << 14) != 0
        func shown(_ c: Channel) -> Bool {
            guard isVisible(c) else { return false }
            if s?.hideMuted ?? false, isMuted(c), mentions(c) == 0, c.id != openChannel { return false }
            if optIn {
                let own = (s?.overrides[c.id]?.flags ?? 0) & (1 << 12) != 0
                let parent = (s?.overrides[c.parentID]?.flags ?? 0) & (1 << 12) != 0
                return own || parent || c.id == openChannel || c.id == g.rulesChannel || mentions(c) > 0
            }
            return true
        }
        func ordered(_ list: [Channel]) -> [Channel] {
            list.sorted { a, b in
                if a.type.isVoice != b.type.isVoice { return !a.type.isVoice }
                return a.position != b.position ? a.position < b.position : a.id < b.id
            }
        }
        var children: [Snowflake: [Channel]] = [:]
        var categories: [Channel] = []
        let known = Set(g.channels.lazy.filter { $0.type == .category }.map(\.id))
        for c in g.channels {
            if c.type == .category { categories.append(c); continue }
            if shown(c) { children[known.contains(c.parentID) ? c.parentID : 0, default: []].append(c) }
        }
        var out: [(Channel?, [Channel])] = []
        if let top = children[0] { out.append((nil, ordered(top))) }
        for c in categories.sorted(by: { $0.position != $1.position ? $0.position < $1.position : $0.id < $1.id }) {
            let list = children[c.id] ?? []
            // Empty categories only show to people who could put something in them.
            if list.isEmpty, !(permissions(c) & Permission.manageChannels != 0) { continue }
            out.append((c, ordered(list)))
        }
        return out
    }

    func sortPrivateChannels() {
        privateChannels.sort { max($0.lastMessageID, $0.id) > max($1.lastMessageID, $1.id) }
    }

    func adoptPrivate(_ j: JSON) {
        guard channels[j["id"].id] == nil else { return }
        for r in j["recipients"] { intern(r) }
        let c = Channel(j)
        channels[c.id] = c
        privateChannels.append(c)
        sortPrivateChannels()
        emit(.privateChannels)
    }

    func noteThread(_ j: JSON) {
        let id = j["id"].id
        if let c = channels[id] { c.update(j); return }
        channels[id] = Channel(j)
    }

    // MARK: Messages

    /// How many channels keep their messages after you leave them.
    private static let cachedChannels = 4
    private static let pageSize = 50

    func log(_ channel: Snowflake) -> MessageLog {
        logOrder.removeAll { $0 == channel }
        logOrder.append(channel)
        if logOrder.count > Store.cachedChannels { logs[logOrder.removeFirst()] = nil }
        if let l = logs[channel] { return l }
        let l = MessageLog()
        logs[channel] = l
        return l
    }

    /// Shortens a channel's history once it's off screen.
    func shrinkLog(_ channel: Snowflake) {
        guard let l = logs[channel], l.messages.count > Store.pageSize, !l.hasNewer else { return }
        l.messages.removeFirst(l.messages.count - Store.pageSize)
        l.hasOlder = true
    }

    private func decode(_ j: JSON, _ channel: Snowflake) -> [Message] {
        j.map { Message($0, channel: channel, store: self) }.sorted { $0.id < $1.id }
    }

    func loadIfNeeded(_ channel: Snowflake) {
        let l = log(channel)
        guard !l.loaded, !l.loading else { return }
        fetch(channel, [:]) { l, new in
            let pending = l.messages.filter { $0.delivery != .sent }
            l.messages = new + pending
            l.hasOlder = new.count == Store.pageSize
            l.hasNewer = false
        }
    }

    func reload(_ channel: Snowflake) {
        let l = log(channel)
        l.loaded = false
        l.loading = false
        loadIfNeeded(channel)
    }

    func loadOlder(_ channel: Snowflake) {
        let l = log(channel)
        guard l.loaded, !l.loading, l.hasOlder, let first = l.messages.first else { return }
        fetch(channel, ["before": String(first.id)]) { l, new in
            l.messages.insert(contentsOf: new, at: 0)
            l.hasOlder = new.count == Store.pageSize
            // A sliding window: scrolling far back drops the newest end instead of growing forever.
            if l.messages.count > 200 { l.messages.removeLast(l.messages.count - 200); l.hasNewer = true }
        }
    }

    func loadNewer(_ channel: Snowflake) {
        let l = log(channel)
        guard l.loaded, !l.loading, l.hasNewer, let last = l.messages.last else { return }
        fetch(channel, ["after": String(last.id)]) { l, new in
            l.messages.append(contentsOf: new)
            l.hasNewer = new.count == Store.pageSize
            if l.messages.count > 200 { l.messages.removeFirst(l.messages.count - 200); l.hasOlder = true }
        }
    }

    func load(_ channel: Snowflake, around id: Snowflake, _ done: @escaping () -> Void) {
        let l = log(channel)
        if l.index(id) != nil { done(); return }
        l.loading = false
        fetch(channel, ["around": String(id)]) { l, new in
            l.messages = new
            l.hasOlder = true
            l.hasNewer = (new.last?.id ?? 0) < (self.channels[channel]?.lastMessageID ?? 0)
            done()
        }
    }

    private func fetch(_ channel: Snowflake, _ query: [String: String], _ merge: @escaping (MessageLog, [Message]) -> Void) {
        let l = log(channel)
        l.loading = true
        var q = query
        q["limit"] = String(Store.pageSize)
        API.shared.get("/channels/\(channel)/messages", q) { [weak self, weak l] r in
            guard let self, let l, self.logs[channel] === l else { return }
            l.loading = false
            guard r.ok else { self.emit(.messages(channel, .failed(r.problem))); return }
            autoreleasepool { merge(l, self.decode(r.json, channel)) }
            l.loaded = true
            self.requestMembers(for: l.messages, channel)
            self.emit(.messages(channel, .loaded))
        }
    }

    /// Asks for nicknames and roles of authors we haven't seen in this server.
    private func requestMembers(for messages: [Message], _ channel: Snowflake) {
        guard let g = channels[channel].flatMap({ guilds[$0.guildID] }) else { return }
        var missing = Set<Snowflake>()
        for m in messages {
            if !m.author.isWebhook, g.members[m.author.id] == nil { missing.insert(m.author.id) }
            for id in m.extras?.mentions ?? [] where g.members[id] == nil { missing.insert(id) }
        }
        guard !missing.isEmpty else { return }
        gateway.send(8, ["guild_id": [String(g.id)], "user_ids": missing.prefix(100).map(String.init), "presences": false] as [String: Any])
    }

    func requestMembers(_ ids: [Snowflake], guild: Snowflake) {
        guard !ids.isEmpty else { return }
        gateway.send(8, ["guild_id": [String(guild)], "user_ids": ids.prefix(100).map(String.init), "presences": true] as [String: Any])
    }

    func searchMembers(_ query: String, guild: Snowflake) {
        gateway.send(8, ["guild_id": [String(guild)], "query": query, "limit": 10, "presences": true] as [String: Any])
    }

    func addPending(_ m: Message) {
        log(m.channelID).messages.append(m)
        emit(.messages(m.channelID, .inserted(m)))
    }

    func confirm(_ pending: Message, with j: JSON) { insert(Message(j, channel: pending.channelID, store: self)) }

    func markFailed(_ m: Message) {
        m.delivery = .failed
        emit(.messages(m.channelID, .updated(m.id)))
    }

    func discard(_ m: Message) {
        guard let l = logs[m.channelID] else { return }
        l.messages.removeAll { $0 === m }
        emit(.messages(m.channelID, .removed([m.id])))
    }

    private func insert(_ m: Message) {
        guard let l = logs[m.channelID], l.loaded else { return }
        if l.messages.contains(where: { $0.id == m.id }) { return }
        if m.nonce != 0, let i = l.messages.firstIndex(where: { $0.nonce == m.nonce && $0.delivery != .sent }) {
            let old = l.messages.remove(at: i)
            let at = l.messages.lastIndex { $0.id < m.id && $0.delivery == .sent }.map { $0 + 1 } ?? 0
            l.messages.insert(m, at: at)
            emit(.messages(m.channelID, .replaced(old: old.id, new: m)))
            return
        }
        if l.hasNewer { return }
        let at = l.messages.lastIndex { $0.delivery == .sent }.map { $0 + 1 } ?? 0
        l.messages.insert(m, at: at)
        if l.messages.count > 250, m.channelID != openChannel || isReading() { l.messages.removeFirst(l.messages.count - 200); l.hasOlder = true; emit(.messages(m.channelID, .loaded)); return }
        emit(.messages(m.channelID, .inserted(m)))
    }

    func message(_ channel: Snowflake, _ id: Snowflake) -> Message? { logs[channel].flatMap { l in l.index(id).map { l.messages[$0] } } }

    // MARK: Member list

    private var subscribed: (guild: Snowflake, channel: Snowflake, ranges: [[Int]]) = (0, 0, [])
    /// The list that came in for this channel, should it have another ID than we worked out.
    private var otherList: String?

    /// Tells the gateway which server is on screen, so it sends typing, presence and member updates for it.
    func subscribe(_ c: Channel?, ranges: [[Int]] = [[0, 99]]) {
        guard let c, c.guildID != 0 else { return }
        let id = c.type.isThread ? c.parentID : c.id
        if subscribed.guild == c.guildID, subscribed.channel == id, subscribed.ranges == ranges { return }
        var all: [String: Any] = [:]
        // Only the server on screen keeps its lists. Say so, or we'd get no names when we come back: Discord sends
        // them once, and after that only what changes. For the same reason, lists stay while you go through channels.
        if subscribed.guild != c.guildID {
            if subscribed.guild != 0 { all[String(subscribed.guild)] = ["channels": [String: Any]()] as [String: Any] }
            memberLists = [:]
        }
        if subscribed.channel != id { otherList = nil }
        subscribed = (c.guildID, id, ranges)
        all[String(c.guildID)] = subscription(id, ranges)
        gateway.send(37, ["subscriptions": all])
        checkMembers()
    }

    private func subscription(_ channel: Snowflake, _ ranges: [[Int]]) -> [String: Any] { ["typing": true, "activities": true, "threads": true, "channels": [String(channel): ranges]] }

    /// Names that still aren't there after a while won't come by themselves: let go of the list and ask anew, once.
    private func checkMembers() {
        let asked = subscribed
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            guard let self, self.connection == .connected, asked.guild == self.subscribed.guild, asked.channel == self.subscribed.channel, asked.ranges == self.subscribed.ranges,
                  let c = self.channels[asked.channel] else { return }
            if let l = self.memberList(c), !l.isMissing(asked.ranges) { return }
            Macord.log.notice("member list incomplete, asking again")
            self.gateway.send(37, ["subscriptions": [String(asked.guild): ["channels": [String: Any]()] as [String: Any]]])
            self.gateway.send(37, ["subscriptions": [String(asked.guild): self.subscription(asked.channel, asked.ranges)]])
        }
    }

    /// Channels that the same people can see share one list.
    func memberList(_ c: Channel) -> MemberList? {
        let c = c.type.isThread ? channels[c.parentID] ?? c : c
        guard let lists = memberLists[c.guildID], let g = guilds[c.guildID] else { return nil }
        return lists[MemberList.id(of: c, in: g)] ?? otherList.flatMap { lists[$0] }
    }

    private func updateMemberList(_ d: JSON) {
        let gid = d["guild_id"].id, id = d["id"].text
        guard let g = guilds[gid], gid == subscribed.guild else { return }
        if let c = channels[subscribed.channel], MemberList.id(of: c, in: g) != id { otherList = id }
        let list = memberLists[gid]?[id] ?? MemberList()
        list.id = id
        memberLists[gid, default: [:]][id] = list
        list.online = d["online_count"].int ?? 0
        list.total = d["member_count"].int ?? 0
        list.groups = d["groups"].map { ($0["id"].text, $0["count"].int ?? 0) }

        func item(_ j: JSON) -> MemberList.Item? {
            if j["group"].exists { return .group(id: j["group"]["id"].text, count: j["group"]["count"].int ?? 0) }
            let m = j["member"]
            guard m.exists else { return nil }
            let u = intern(m["user"])
            g.members[u.id] = Member(m)
            if m["presence"].exists { presences[u.id] = Presence(m["presence"]) }
            return .member(u.id)
        }
        for op in d["ops"] {
            switch op["op"].text {
            case "SYNC":
                let start = op["range"][0].int ?? 0
                for (i, j) in op["items"].enumerated() {
                    while list.items.count <= start + i { list.items.append(nil) }
                    list.items[start + i] = item(j)
                }
            case "INVALIDATE":
                let a = op["range"][0].int ?? 0, b = op["range"][1].int ?? 0
                for i in a...max(a, b) where i < list.items.count { list.items[i] = nil }
            case "INSERT":
                let i = op["index"].int ?? 0
                if i <= list.items.count { list.items.insert(item(op["item"]), at: i) }
            case "UPDATE":
                let i = op["index"].int ?? 0
                if i < list.items.count { list.items[i] = item(op["item"]) }
            case "DELETE":
                let i = op["index"].int ?? 0
                if i < list.items.count { list.items.remove(at: i) }
            default: break
            }
        }
        let rows = list.groups.reduce(0) { $0 + $1.count + 1 }
        if list.items.count > rows { list.items.removeLast(list.items.count - rows) }
        emit(.members(guild: gid))
    }

    // MARK: Events

    private func handle(_ name: String, _ d: JSON) {
        guard isReady else { return }
        switch name {
        case "READY_SUPPLEMENTAL": supplement(d)

        case "MESSAGE_CREATE": created(d)
        case "MESSAGE_UPDATE":
            let channel = d["channel_id"].id
            guard let l = logs[channel], let i = l.index(d["id"].id) else { return }
            if d["author"].exists {
                let new = Message(d, channel: channel, store: self)
                // Updates leave out who reacted, so keep what we know.
                if let old = l.messages[i].extras?.reactions, !old.isEmpty, !d["reactions"].isArray { let e = new.extras ?? Message.Extras(); e.reactions = old; new.extras = e }
                if new.reply == nil { new.reply = l.messages[i].reply }
                l.messages[i] = new
            } else if d["embeds"].isArray {
                let e = l.messages[i].extras ?? Message.Extras()
                e.embeds = d["embeds"].map(Embed.init)
                l.messages[i].extras = e
            }
            emit(.messages(channel, .updated(d["id"].id)))
        case "MESSAGE_DELETE": removed([d["id"].id], d["channel_id"].id)
        case "MESSAGE_DELETE_BULK": removed(d["ids"].map(\.id), d["channel_id"].id)
        case "MESSAGE_REACTION_ADD", "MESSAGE_REACTION_REMOVE":
            guard let m = message(d["channel_id"].id, d["message_id"].id) else { return }
            if d["burst"].bool { return }
            m.react(Emoji(d["emoji"]), me: d["user_id"].id == me.id, delta: name.hasSuffix("ADD") ? 1 : -1)
            emit(.messages(m.channelID, .updated(m.id)))
        case "MESSAGE_REACTION_ADD_MANY":
            guard let m = message(d["channel_id"].id, d["message_id"].id) else { return }
            for r in d["reactions"] {
                let mine = r["users"].contains { $0.id == me.id }
                let others = r["users"].count - (mine ? 1 : 0)
                if mine { m.react(Emoji(r["emoji"]), me: true, delta: 1) }
                if others > 0 { m.react(Emoji(r["emoji"]), me: false, delta: others) }
            }
            emit(.messages(m.channelID, .updated(m.id)))
        case "MESSAGE_REACTION_REMOVE_ALL", "MESSAGE_REACTION_REMOVE_EMOJI":
            guard let m = message(d["channel_id"].id, d["message_id"].id) else { return }
            if name.hasSuffix("ALL") { m.extras?.reactions = [] } else { let e = Emoji(d["emoji"]); m.extras?.reactions.removeAll { $0.emoji == e } }
            emit(.messages(m.channelID, .updated(m.id)))
        case "MESSAGE_POLL_VOTE_ADD", "MESSAGE_POLL_VOTE_REMOVE":
            guard let m = message(d["channel_id"].id, d["message_id"].id), let p = m.extras?.poll,
                  let i = p.answers.firstIndex(where: { $0.id == d["answer_id"].int }) else { return }
            let add = name.hasSuffix("ADD"), mine = d["user_id"].id == me.id
            if mine { if p.answers[i].mine == add { return }; p.answers[i].mine = add }
            p.answers[i].votes = max(0, p.answers[i].votes + (add ? 1 : -1))
            emit(.messages(m.channelID, .updated(m.id)))
        case "MESSAGE_ACK":
            guard (d["ack_type"].int ?? 0) == 0 else { return }
            let id = d["channel_id"].id
            readStates[id] = ReadState(lastRead: d["message_id"].id, mentions: Int32(truncatingIfNeeded: d["mention_count"].int ?? 0))
            emit(.unread(channel: id, guild: channels[id]?.guildID ?? 0))

        case "TYPING_START":
            let channel = d["channel_id"].id, user = d["user_id"].id
            guard user != me.id else { return }
            if d["member"].exists { intern(d["member"]["user"]); guilds[d["guild_id"].id]?.members[user] = Member(d["member"]) }
            typing[channel, default: [:]][user] = Date().addingTimeInterval(10)
            if channel == openChannel { emit(.typing(channel)) }

        case "PRESENCE_UPDATE":
            let id = d["user"]["id"].id
            if d["user"]["username"].exists { intern(d["user"]) }
            let p = Presence(d)
            if p.status == .offline { presences[id] = nil } else { presences[id] = p }
            emit(.presence(id))
        case "SESSIONS_REPLACE": break

        case "GUILD_CREATE":
            let g = Guild(d)
            for m in d["members"] { if m["user"].exists { intern(m["user"]) } }
            for p in d["presences"] { presences[p["user"]["id"].id] = Presence(p) }
            guilds[g.id] = g
            index(g)
            readSettings()
            emit(.guilds)
            emit(.guild(g.id))
        case "GUILD_UPDATE":
            guard let g = guilds[d["id"].id] else { return }
            g.update(d)
            emit(.guilds)
            emit(.guild(g.id))
        case "GUILD_DELETE":
            let id = d["id"].id
            if d["unavailable"].bool { guilds[id]?.unavailable = true } else if let g = guilds.removeValue(forKey: id) {
                for c in g.channels + g.threads { channels[c.id] = nil; logs[c.id] = nil }
                readSettings()
            }
            emit(.guilds)
        case "GUILD_ROLE_CREATE", "GUILD_ROLE_UPDATE":
            guard let g = guilds[d["guild_id"].id] else { return }
            let r = Role(d["role"])
            g.roles.removeAll { $0.id == r.id }
            g.roles.append(r)
            g.sortRoles()
            emit(.guild(g.id))
        case "GUILD_ROLE_DELETE":
            guard let g = guilds[d["guild_id"].id] else { return }
            g.roles.removeAll { $0.id == d["role_id"].id }
            g.invalidatePermissions()
            emit(.guild(g.id))
        case "GUILD_EMOJIS_UPDATE": guilds[d["guild_id"].id]?.emojis = d["emojis"].map(Emoji.init); emit(.guild(d["guild_id"].id))
        case "GUILD_STICKERS_UPDATE": guilds[d["guild_id"].id]?.stickers = d["stickers"].map(Sticker.init)
        case "GUILD_MEMBER_UPDATE", "GUILD_MEMBER_ADD":
            guard let g = guilds[d["guild_id"].id] else { return }
            let u = intern(d["user"])
            g.members[u.id] = Member(d)
            if u.id == me.id { g.invalidatePermissions(); emit(.guild(g.id)) }
            emit(.members(guild: g.id))
        case "GUILD_MEMBER_REMOVE":
            guilds[d["guild_id"].id]?.members[d["user"]["id"].id] = nil
        case "GUILD_MEMBERS_CHUNK":
            guard let g = guilds[d["guild_id"].id] else { return }
            for m in d["members"] { let u = intern(m["user"]); g.members[u.id] = Member(m) }
            for p in d["presences"] { presences[p["user"]["id"].id] = Presence(p) }
            emit(.members(guild: g.id))
        case "GUILD_MEMBER_LIST_UPDATE": updateMemberList(d)

        case "CHANNEL_CREATE":
            let c = Channel(d)
            for r in d["recipients"] { intern(r) }
            channels[c.id] = c
            if c.guildID != 0 { guilds[c.guildID]?.channels.append(c); emit(.guild(c.guildID)) } else {
                privateChannels.removeAll { $0.id == c.id }
                privateChannels.append(c)
                sortPrivateChannels()
                emit(.privateChannels)
            }
        case "CHANNEL_UPDATE":
            guard let c = channels[d["id"].id] else { return }
            c.update(d)
            guilds[c.guildID]?.threads.forEach { if $0.parentID == c.id { $0.cachedPermissions = nil } }
            emit(.channel(c.id))
            if c.guildID != 0 { emit(.guild(c.guildID)) } else { emit(.privateChannels) }
        case "CHANNEL_DELETE":
            let id = d["id"].id
            guard let c = channels.removeValue(forKey: id) else { return }
            logs[id] = nil
            if c.guildID != 0 { guilds[c.guildID]?.channels.removeAll { $0.id == id }; emit(.guild(c.guildID)) } else {
                privateChannels.removeAll { $0.id == id }
                emit(.privateChannels)
            }
        case "CHANNEL_RECIPIENT_ADD":
            let u = intern(d["user"])
            if let c = channels[d["channel_id"].id], !c.recipients.contains(u.id) { c.recipients.append(u.id); emit(.channel(c.id)); emit(.privateChannels) }
        case "CHANNEL_RECIPIENT_REMOVE":
            if let c = channels[d["channel_id"].id] { c.recipients.removeAll { $0 == d["user"]["id"].id }; emit(.channel(c.id)); emit(.privateChannels) }
        case "CHANNEL_UNREAD_UPDATE":
            for c in d["channel_unread_updates"] { channels[c["id"].id].map { $0.lastMessageID = max($0.lastMessageID, c["last_message_id"].id) } }
            emit(.unread(channel: 0, guild: d["guild_id"].id))

        case "THREAD_CREATE", "THREAD_UPDATE":
            let id = d["id"].id, gid = d["guild_id"].id
            let c: Channel
            if let known = channels[id] { known.update(d); c = known } else { c = Channel(d, guild: gid); channels[id] = c }
            if d["member"].exists { c.thread?.joined = true }
            if name == "THREAD_CREATE", let p = channels[c.parentID], p.type.isForum { p.lastMessageID = max(p.lastMessageID, id) }
            guard let g = guilds[gid] else { return }
            if c.thread?.archived ?? false || !(c.thread?.joined ?? false) { g.threads.removeAll { $0.id == id } } else if !g.threads.contains(where: { $0.id == id }) { g.threads.append(c) }
            emit(.channel(id))
            emit(.guild(gid))
        case "THREAD_DELETE":
            channels[d["id"].id] = nil
            guilds[d["guild_id"].id]?.threads.removeAll { $0.id == d["id"].id }
            emit(.guild(d["guild_id"].id))
        case "THREAD_LIST_SYNC":
            guard let g = guilds[d["guild_id"].id] else { return }
            let joined = Set(d["members"].map { $0["id"].id })
            for t in d["threads"] {
                let id = t["id"].id
                let c: Channel
                if let known = channels[id] { known.update(t); c = known } else if joined.contains(id) { c = Channel(t, guild: g.id); channels[id] = c } else { continue }
                if joined.contains(id) {
                    c.thread?.joined = true
                    if !g.threads.contains(where: { $0.id == id }) { g.threads.append(c) }
                }
            }
            emit(.guild(g.id))
        case "THREAD_MEMBER_UPDATE":
            guard let c = channels[d["id"].id], let g = guilds[c.guildID] else { return }
            c.thread?.joined = true
            if !g.threads.contains(where: { $0.id == c.id }) { g.threads.append(c) }
            emit(.guild(g.id))
        case "THREAD_MEMBERS_UPDATE":
            guard let c = channels[d["id"].id], let g = guilds[c.guildID], d["removed_member_ids"].contains(where: { $0.id == me.id }) else { return }
            c.thread?.joined = false
            g.threads.removeAll { $0.id == c.id }
            emit(.guild(g.id))

        case "PASSIVE_UPDATE_V2":
            guard let g = guilds[d["guild_id"].id] else { return }
            for c in d["updated_channels"] { channels[c["id"].id].map { $0.lastMessageID = max($0.lastMessageID, c["last_message_id"].id) } }
            for m in d["updated_members"] { if m["user"].exists { intern(m["user"]) }; g.members[m["user"].exists ? m["user"]["id"].id : m["user_id"].id] = Member(m) }
            for v in d["updated_voice_states"] { g.voice[v["user_id"].id] = VoiceState(v) }
            for v in d["removed_voice_states"] { g.voice[v.id] = nil }
            emit(.unread(channel: 0, guild: g.id))
            if d["updated_voice_states"].count + d["removed_voice_states"].count > 0 { emit(.voice(guild: g.id)) }

        case "VOICE_STATE_UPDATE": voiceState(d)
        case "VOICE_CHANNEL_EFFECT_SEND": Soundboard.shared.heard(d)
        case "GUILD_SOUNDBOARD_SOUND_CREATE", "GUILD_SOUNDBOARD_SOUND_UPDATE", "GUILD_SOUNDBOARD_SOUND_DELETE", "GUILD_SOUNDBOARD_SOUNDS_UPDATE": Soundboard.shared.changed(d["guild_id"].id)
        case "STAGE_INSTANCE_CREATE", "STAGE_INSTANCE_UPDATE", "STAGE_INSTANCE_DELETE":
            guard let g = guilds[d["guild_id"].id] else { return }
            g.stages[d["channel_id"].id] = name == "STAGE_INSTANCE_DELETE" ? nil : d["topic"].text
            emit(.voice(guild: g.id))
        case "VOICE_SERVER_UPDATE", "STREAM_CREATE", "STREAM_SERVER_UPDATE", "STREAM_UPDATE", "STREAM_DELETE": onVoiceEvent?(name, d)
        case "CALL_CREATE", "CALL_UPDATE":
            let id = d["channel_id"].id
            var c = calls[id] ?? Call(ringing: [], voice: [:])
            c.ringing = d["ringing"].map(\.id)
            for v in d["voice_states"] { c.voice[v["user_id"].id] = VoiceState(v) }
            calls[id] = c
            emit(.call(id))
        case "CALL_DELETE":
            calls[d["channel_id"].id] = nil
            emit(.call(d["channel_id"].id))

        case "RELATIONSHIP_ADD", "RELATIONSHIP_UPDATE":
            let id = d["user"].exists ? intern(d["user"]).id : d["id"].id
            if let t = d["type"].uint { relationships[id] = RelationshipType(rawValue: UInt8(truncatingIfNeeded: t)) ?? RelationshipType.none }
            if d["nickname"].isPresent { nicknames[id] = d["nickname"].string }
            emit(.relationships)
        case "RELATIONSHIP_REMOVE":
            relationships[d["id"].id] = nil
            emit(.relationships)

        case "USER_UPDATE":
            me.update(d)
            premium = d["premium_type"].int ?? premium
            emit(.me)
        case "USER_GUILD_SETTINGS_UPDATE":
            let id = d["guild_id"].id
            guildSettings[id] = GuildSettings(d)
            emit(.notificationSettings(id))
        case "USER_SETTINGS_PROTO_UPDATE":
            guard d["settings"]["type"].int == 1, let data = d["settings"]["proto"].string.flatMap({ Data(base64Encoded: $0) }) else { return }
            let fields = ProtoField.parse(data)
            if d["partial"].bool { for f in fields { settingsProto.removeAll { $0.number == f.number }; settingsProto.append(f) } } else { settingsProto = fields }
            readSettings()
            emit(.guilds)
            emit(.me)

        case "INTERACTION_CREATE", "INTERACTION_SUCCESS", "INTERACTION_FAILURE", "INTERACTION_MODAL_CREATE", "APPLICATION_COMMAND_AUTOCOMPLETE_RESPONSE": onInteraction?(name, d)
        default: break
        }
    }

    private func supplement(_ d: JSON) {
        var order: [Guild?] = []
        for g in d["guilds"] {
            let guild = guilds[g["id"].id]
            order.append(guild)
            for v in g["voice_states"] { guild?.voice[v["user_id"].id] = VoiceState(v) }
        }
        for (i, list) in d["merged_members"].enumerated() where i < order.count {
            for m in list { order[i]?.members[m["user_id"].id] = Member(m) }
        }
        for p in d["merged_presences"]["friends"] { presences[p["user_id"].id] = Presence(p) }
        for list in d["merged_presences"]["guilds"] { for p in list { presences[p["user_id"].id] = Presence(p) } }
        for c in d["lazy_private_channels"] where channels[c["id"].id] == nil {
            for r in c["recipients"] { intern(r) }
            let ch = Channel(c)
            channels[ch.id] = ch
            privateChannels.append(ch)
        }
        sortPrivateChannels()
        emit(.privateChannels)
        emit(.relationships)
        for g in order.compactMap({ $0 }) where !g.voice.isEmpty { emit(.voice(guild: g.id)) }
        Memory.trim()
    }

    private func created(_ d: JSON) {
        let id = d["id"].id, channel = d["channel_id"].id
        guard let c = channels[channel] else { return }
        let m = Message(d, channel: channel, store: self)
        m.guildID = c.guildID
        if d["member"].exists, !m.author.isWebhook { guilds[c.guildID]?.members[m.author.id] = Member(d["member"]) }
        if m.type == 20 || m.type == 23, let i = d["interaction_metadata"]["user"].exists ? d["interaction_metadata"]["user"] : nil { intern(i) }
        c.lastMessageID = max(c.lastMessageID, id)
        typing[channel]?[m.author.id] = nil
        insert(m)

        if c.type.isPrivate { sortPrivateChannels(); emit(.privateChannels) }
        let mine = m.author.id == me.id
        var r = readStates[channel] ?? ReadState(lastRead: 0, mentions: 0)
        if mine {
            r = ReadState(lastRead: id, mentions: 0)
        } else if isBlocked(m.author.id) {
            if r.lastRead != 0, !isUnread(c) { r.lastRead = id }
        } else {
            let mentioned = mentionsMe(m)
            if mentioned || (c.type.isPrivate && !isMuted(c)) { r.mentions += 1 }
            let reading = channel == openChannel && isReading()
            if !reading, shouldNotify(m, c, mentioned) { onNotify?(m, c) }
        }
        readStates[channel] = r
        emit(.unread(channel: channel, guild: c.guildID))
        emit(.typing(channel))
    }

    private func shouldNotify(_ m: Message, _ c: Channel, _ mentioned: Bool) -> Bool {
        if status == .dnd || m.flags & (1 << 12) != 0 { return false }
        if isMuted(c) || (c.guildID != 0 && isMuted(guild: c.guildID)) { return false }
        if c.type.isPrivate { return m.type != 3 }
        if m.isSystem { return false }
        switch level(c) {
        case 0: return !c.type.isThread || c.thread?.joined ?? false
        case 1: return mentioned
        default: return false
        }
    }

    private func removed(_ ids: [Snowflake], _ channel: Snowflake) {
        guard let l = logs[channel] else { return }
        l.messages.removeAll { ids.contains($0.id) }
        emit(.messages(channel, .removed(ids)))
    }

    private func voiceState(_ d: JSON) {
        let gid = d["guild_id"].id, user = d["user_id"].id
        let v = VoiceState(d)
        if d["member"].exists { intern(d["member"]["user"]); guilds[gid]?.members[user] = Member(d["member"]) }
        if gid != 0 {
            guilds[gid]?.voice[user] = v.channelID == 0 ? nil : v
            emit(.voice(guild: gid))
        } else {
            for (id, c) in calls where c.voice[user] != nil && id != v.channelID { calls[id]!.voice[user] = nil; emit(.call(id)) }
            if v.channelID != 0 {
                calls[v.channelID, default: Call(ringing: [], voice: [:])].voice[user] = v
                calls[v.channelID]!.ringing.removeAll { $0 == user }
                emit(.call(v.channelID))
            }
        }
        if user == me.id { onVoiceEvent?("VOICE_STATE_UPDATE", d) }
    }

    func typists(_ channel: Snowflake) -> [Snowflake] {
        guard let t = typing[channel] else { return [] }
        let live = t.filter { $0.value > Date() && !isBlocked($0.key) }
        typing[channel] = live.isEmpty ? nil : live
        return live.keys.sorted()
    }

    /// Voice states for everyone in a voice channel or call, sorted by name.
    func occupants(_ c: Channel) -> [(user: User, state: VoiceState)] {
        let states = c.guildID != 0 ? guilds[c.guildID]?.voice ?? [:] : calls[c.id]?.voice ?? [:]
        return states.filter { $0.value.channelID == c.id }
            .compactMap { id, s in users[id].map { ($0, s) } }
            .sorted { name($0.0, in: c.guildID).localizedCaseInsensitiveCompare(name($1.0, in: c.guildID)) == .orderedAscending }
    }

    /// Forgets people we no longer need a name for. Runs when the app has been idle in the background.
    func prune() {
        guard isReady else { return }
        var keep = Set<Snowflake>([me.id])
        keep.formUnion(relationships.keys)
        for c in privateChannels { keep.formUnion(c.recipients) }
        for g in guilds.values { keep.formUnion(g.voice.keys) }
        for c in calls.values { keep.formUnion(c.voice.keys) }
        for l in logs.values {
            for m in l.messages {
                keep.insert(m.author.id)
                keep.formUnion(m.extras?.mentions ?? [])
                if let r = m.reply { keep.insert(r.author.id); keep.formUnion(r.extras?.mentions ?? []) }
                if let u = m.extras?.commandUser { keep.insert(u.id) }
            }
        }
        for l in memberLists.values.flatMap(\.values) { for case .member(let id)? in l.items { keep.insert(id) } }
        guard users.count > keep.count + 200 else { return }
        users = users.filter { keep.contains($0.key) }
        presences = presences.filter { keep.contains($0.key) }
        for g in guilds.values { g.members = g.members.filter { keep.contains($0.key) } }
    }
}
