import Foundation

typealias Snowflake = UInt64

extension Snowflake {
    static let epoch: UInt64 = 1_420_070_400_000

    var date: Date { Date(timeIntervalSince1970: Double((self >> 22) + Snowflake.epoch) / 1000) }

    static func at(_ date: Date) -> Snowflake {
        let ms = UInt64(Swift.max(0, date.timeIntervalSince1970 * 1000))
        return ms > epoch ? (ms - epoch) << 22 : 0
    }

    private static var counter: UInt64 = 0
    /// A client-side ID, used as a message nonce.
    static func nonce() -> Snowflake { counter = (counter + 1) & 0xFFF; return at(Date()) | counter }
}

/// A CDN asset hash. Nearly all of them are 32 hex digits, so they fit in 17 bytes instead of a heap string.
struct ImageHash: Hashable {
    private var high: UInt64 = 0
    private var low: UInt64 = 0
    private var flags: UInt8 = 0
    private static var unusual: [String] = []
    private static let lock = NSLock()

    init?(_ s: String?) {
        guard var t = s.map({ $0[...] }), !t.isEmpty else { return nil }
        if t.hasPrefix("a_") { flags = 1; t = t.dropFirst(2) }
        if t.utf8.count == 32, let h = UInt64(t.prefix(16), radix: 16), let l = UInt64(t.suffix(16), radix: 16) {
            high = h; low = l
        } else {
            flags = s!.hasPrefix("a_") ? 3 : 2
            ImageHash.lock.lock(); defer { ImageHash.lock.unlock() }
            if let i = ImageHash.unusual.firstIndex(of: s!) { low = UInt64(i) } else {
                low = UInt64(ImageHash.unusual.count)
                ImageHash.unusual.append(s!)
            }
        }
    }

    var animated: Bool { flags & 1 != 0 }

    var string: String {
        if flags & 2 != 0 { ImageHash.lock.lock(); defer { ImageHash.lock.unlock() }; return ImageHash.unusual[Int(low)] }
        func hex(_ v: UInt64) -> String { let s = String(v, radix: 16); return String(repeating: "0", count: 16 - s.count) + s }
        return (animated ? "a_" : "") + hex(high) + hex(low)
    }
}

enum Status: UInt8 {
    case offline, online, idle, dnd, streaming, invisible

    init(_ s: String) {
        switch s {
        case "online": self = .online
        case "idle": self = .idle
        case "dnd": self = .dnd
        case "invisible": self = .invisible
        default: self = .offline
        }
    }

    var wire: String {
        switch self {
        case .online, .streaming: "online"
        case .idle: "idle"
        case .dnd: "dnd"
        case .invisible: "invisible"
        case .offline: "offline"
        }
    }

    var label: String {
        switch self {
        case .online, .streaming: "Online"
        case .idle: "Idle"
        case .dnd: "Do Not Disturb"
        case .invisible: "Invisible"
        case .offline: "Offline"
        }
    }
}

final class User {
    let id: Snowflake
    var username: String
    var globalName: String?
    var avatar: ImageHash?
    var discriminator: UInt16
    var flags: UInt32
    var isBot: Bool
    /// The four-letter server tag shown after a name.
    var badge: String?
    var isWebhook = false

    init(_ j: JSON) {
        id = j["id"].id
        username = j["username"].text
        globalName = j["global_name"].string
        avatar = ImageHash(j["avatar"].string)
        discriminator = UInt16(truncatingIfNeeded: j["discriminator"].uint ?? 0)
        flags = UInt32(truncatingIfNeeded: j["public_flags"].uint ?? 0)
        isBot = j["bot"].bool
        badge = User.badge(j)
    }

    private static func badge(_ j: JSON) -> String? { let g = j["primary_guild"]; return g["identity_enabled"].bool ? g["tag"].string : nil }

    func update(_ j: JSON) {
        if let s = j["username"].string { username = s }
        if j["global_name"].isPresent { globalName = j["global_name"].string }
        if j["avatar"].isPresent { avatar = ImageHash(j["avatar"].string) }
        if let d = j["discriminator"].uint { discriminator = UInt16(truncatingIfNeeded: d) }
        if j["bot"].bool { isBot = true }
        if j["primary_guild"].isPresent { badge = User.badge(j) }
    }

    var name: String { globalName ?? username }
    var tag: String { discriminator == 0 ? username : "\(username)#\(String(format: "%04d", discriminator))" }
    var isVerifiedBot: Bool { flags & (1 << 16) != 0 }
    /// Which of the built-in placeholder tints to use when there is no picture.
    var placeholder: Int { Int(discriminator == 0 ? (id >> 22) % 6 : UInt64(discriminator) % 5) }
}

struct Member {
    var nick: String?
    var avatar: ImageHash?
    var roles: [Snowflake] = []
    var joined: Date?
    var boosting = false
    var timeoutUntil: Date?

    init() {}
    init(_ j: JSON) {
        nick = j["nick"].string
        avatar = ImageHash(j["avatar"].string)
        roles = j["roles"].map(\.id)
        joined = j["joined_at"].date
        boosting = j["premium_since"].exists
        timeoutUntil = j["communication_disabled_until"].date
    }
}

struct Role {
    var id: Snowflake
    var name: String
    var color: UInt32
    var position: Int32
    var permissions: UInt64
    var hoist: Bool
    var mentionable: Bool
    var managed: Bool

    init(_ j: JSON) {
        id = j["id"].id
        name = j["name"].text
        color = UInt32(truncatingIfNeeded: j["colors"]["primary_color"].uint ?? j["color"].uint ?? 0)
        position = Int32(truncatingIfNeeded: j["position"].int ?? 0)
        permissions = j["permissions"].uint ?? 0
        hoist = j["hoist"].bool
        mentionable = j["mentionable"].bool
        managed = j["managed"].bool
    }
}

struct Emoji: Hashable {
    var id: Snowflake       // 0 for a Unicode emoji
    var name: String
    var animated: Bool = false
    var available: Bool = true
    var roles: [Snowflake] = []

    init(id: Snowflake, name: String, animated: Bool = false) { self.id = id; self.name = name; self.animated = animated }
    init(_ j: JSON) {
        id = j["id"].id
        name = j["name"].text
        animated = j["animated"].bool
        available = !j["available"].isPresent || j["available"].bool
        roles = j["roles"].map(\.id)
    }

    static func == (a: Emoji, b: Emoji) -> Bool { a.id == b.id && (a.id != 0 || a.name == b.name) }
    func hash(into h: inout Hasher) { h.combine(id); if id == 0 { h.combine(name) } }

    /// The form reaction endpoints want.
    var apiName: String { id == 0 ? name : "\(name):\(id)" }
    /// The form that goes into message text.
    var markup: String { id == 0 ? name : "<\(animated ? "a" : ""):\(name):\(id)>" }
}

struct Sticker {
    var id: Snowflake
    var name: String
    var format: UInt8       // 1 PNG, 2 APNG, 3 Lottie, 4 GIF

    init(_ j: JSON) {
        id = j["id"].id
        name = j["name"].text
        format = UInt8(truncatingIfNeeded: j["format_type"].uint ?? 1)
    }
}

struct Overwrite {
    var id: Snowflake
    var allow: UInt64
    var deny: UInt64
    var isMember: Bool

    init(_ j: JSON) {
        id = j["id"].id
        allow = j["allow"].uint ?? 0
        deny = j["deny"].uint ?? 0
        isMember = j["type"].string == "1" || j["type"].string == "member"
    }
}

enum ChannelType: UInt8 {
    case text = 0, dm, voice, group, category, news, store
    case newsThread = 10, thread, privateThread, stage, directory, forum, media, unknown = 255

    var isThread: Bool { self == .newsThread || self == .thread || self == .privateThread }
    var isVoice: Bool { self == .voice || self == .stage }
    var isForum: Bool { self == .forum || self == .media }
    var isPrivate: Bool { self == .dm || self == .group }
}

struct ForumTag {
    var id: Snowflake
    var name: String
    var emoji: Emoji?
    init(_ j: JSON) {
        id = j["id"].id
        name = j["name"].text
        if j["emoji_id"].exists { emoji = Emoji(id: j["emoji_id"].id, name: "") } else if let n = j["emoji_name"].string { emoji = Emoji(id: 0, name: n) }
    }
}

/// Details only threads have, split off so ordinary channels stay small.
final class ThreadInfo {
    var archived: Bool, locked: Bool, joined: Bool
    var messageCount: Int32, memberCount: Int32
    var tags: [Snowflake]
    init(_ j: JSON) {
        let m = j["thread_metadata"]
        archived = m["archived"].bool
        locked = m["locked"].bool
        joined = j["member"].exists
        messageCount = Int32(truncatingIfNeeded: j["message_count"].int ?? 0)
        memberCount = Int32(truncatingIfNeeded: j["member_count"].int ?? 0)
        tags = j["applied_tags"].map(\.id)
    }
}

final class Channel {
    let id: Snowflake
    var type: ChannelType
    var nsfw = false
    var spam = false
    /// From someone you haven't accepted yet.
    var isRequest = false
    var position: Int32 = 0
    var guildID: Snowflake
    var parentID: Snowflake = 0
    var lastMessageID: Snowflake = 0
    var ownerID: Snowflake = 0
    var name: String
    var topic: String?
    var overwrites: [Overwrite] = []
    var recipients: [Snowflake] = []
    var icon: ImageHash?
    var slowmode: Int32 = 0
    var userLimit: Int32 = 0
    var bitrate: Int32 = 64000
    var thread: ThreadInfo?
    var tags: [ForumTag] = []
    /// Cached result of the permission calculation; cleared when roles or overwrites change.
    var cachedPermissions: UInt64?

    init(_ j: JSON, guild: Snowflake = 0) {
        id = j["id"].id
        type = ChannelType(rawValue: UInt8(truncatingIfNeeded: j["type"].uint ?? 255)) ?? .unknown
        guildID = guild != 0 ? guild : j["guild_id"].id
        name = j["name"].text
        update(j)
    }

    func update(_ j: JSON) {
        cachedPermissions = nil
        if let t = j["type"].uint { type = ChannelType(rawValue: UInt8(truncatingIfNeeded: t)) ?? .unknown }
        if j["name"].isPresent { name = j["name"].text }
        if j["topic"].isPresent { topic = j["topic"].string.flatMap { $0.isEmpty ? nil : $0 } }
        if let p = j["position"].int { position = Int32(truncatingIfNeeded: p) }
        if j["parent_id"].isPresent { parentID = j["parent_id"].id }
        if j["last_message_id"].exists { lastMessageID = Swift.max(lastMessageID, j["last_message_id"].id) }
        if j["owner_id"].exists { ownerID = j["owner_id"].id }
        if j["nsfw"].isPresent { nsfw = j["nsfw"].bool }
        if j["is_message_request"].isPresent { isRequest = j["is_message_request"].bool }
        if j["is_spam"].isPresent { spam = j["is_spam"].bool }
        if j["permission_overwrites"].isArray { overwrites = j["permission_overwrites"].map(Overwrite.init) }
        if j["icon"].isPresent { icon = ImageHash(j["icon"].string) }
        if let v = j["rate_limit_per_user"].int { slowmode = Int32(truncatingIfNeeded: v) }
        if let v = j["user_limit"].int { userLimit = Int32(truncatingIfNeeded: v) }
        if let v = j["bitrate"].int { bitrate = Int32(truncatingIfNeeded: v) }
        if j["recipient_ids"].isArray { recipients = j["recipient_ids"].map(\.id) }
        if j["recipients"].isArray { recipients = j["recipients"].map { $0["id"].id } }
        if j["available_tags"].isArray { tags = j["available_tags"].map(ForumTag.init) }
        if j["thread_metadata"].exists {
            let wasJoined = thread?.joined ?? false
            thread = ThreadInfo(j)
            if wasJoined { thread!.joined = true }
        }
    }
}

final class Guild {
    let id: Snowflake
    var name = ""
    var icon: ImageHash?
    var banner: ImageHash?
    var ownerID: Snowflake = 0
    var memberCount = 0
    var unavailable = false
    var boosts = 0
    var defaultLevel: UInt8 = 0
    var rulesChannel: Snowflake = 0
    var vanity: String?
    var roles: [Role] = []              // highest first
    var channels: [Channel] = []
    var threads: [Channel] = []
    var emojis: [Emoji] = []
    var stickers: [Sticker] = []
    var members: [Snowflake: Member] = [:]
    var voice: [Snowflake: VoiceState] = [:]
    var myPermissions: UInt64?
    /// What stages that are live are about, by channel.
    var stages: [Snowflake: String] = [:]

    init(_ j: JSON) {
        id = j["id"].id
        unavailable = j["unavailable"].bool
        update(j)
        if j["channels"].isArray { channels = j["channels"].map { Channel($0, guild: id) } }
        threads = j["threads"].map { Channel($0, guild: id) }
        threads.forEach { $0.thread?.joined = true }
        for m in j["members"] { members[m["user"].exists ? m["user"]["id"].id : m["user_id"].id] = Member(m) }
        for t in j["stage_instances"] { stages[t["channel_id"].id] = t["topic"].text }
        for v in j["voice_states"] { voice[v["user_id"].id] = VoiceState(v) }
    }

    func update(_ j: JSON) {
        let p = j["properties"].exists ? j["properties"] : j
        if let n = p["name"].string { name = n }
        if p["icon"].isPresent { icon = ImageHash(p["icon"].string) }
        if p["banner"].isPresent { banner = ImageHash(p["banner"].string) }
        if p["owner_id"].exists { ownerID = p["owner_id"].id }
        if let l = p["default_message_notifications"].uint { defaultLevel = UInt8(truncatingIfNeeded: l) }
        if p["rules_channel_id"].isPresent { rulesChannel = p["rules_channel_id"].id }
        if p["vanity_url_code"].isPresent { vanity = p["vanity_url_code"].string }
        if let c = j["member_count"].int { memberCount = c }
        if let c = j["premium_subscription_count"].int { boosts = c }
        if j["roles"].isArray { roles = j["roles"].map(Role.init); sortRoles() }
        if j["emojis"].isArray { emojis = j["emojis"].map(Emoji.init) }
        if j["stickers"].isArray { stickers = j["stickers"].map(Sticker.init) }
    }

    func sortRoles() {
        roles.sort { $0.position != $1.position ? $0.position > $1.position : $0.id < $1.id }
        invalidatePermissions()
    }

    func invalidatePermissions() {
        myPermissions = nil
        channels.forEach { $0.cachedPermissions = nil }
        threads.forEach { $0.cachedPermissions = nil }
    }

    func role(_ id: Snowflake) -> Role? { roles.first { $0.id == id } }

    /// The colour of a member's highest coloured role, or 0.
    func color(of user: Snowflake) -> UInt32 { members[user].map { color(roles: $0.roles) } ?? 0 }
    func color(roles held: [Snowflake]) -> UInt32 {
        held.isEmpty ? 0 : roles.first { $0.color != 0 && held.contains($0.id) }?.color ?? 0
    }
}

struct VoiceState {
    var channelID: Snowflake
    var sessionID: String
    var mute: Bool, deaf: Bool, selfMute: Bool, selfDeaf: Bool, video: Bool, stream: Bool, suppress: Bool
    /// Wants to speak on a stage.
    var raised: Bool

    init(_ j: JSON) {
        channelID = j["channel_id"].id
        sessionID = j["session_id"].text
        mute = j["mute"].bool
        deaf = j["deaf"].bool
        selfMute = j["self_mute"].bool
        selfDeaf = j["self_deaf"].bool
        video = j["self_video"].bool
        stream = j["self_stream"].bool
        suppress = j["suppress"].bool
        raised = j["request_to_speak_timestamp"].string != nil
    }
}

struct Activity {
    var type: UInt8         // 0 playing, 1 streaming, 2 listening, 3 watching, 4 custom, 5 competing
    var name: String
    var details: String?
    var state: String?
    var emoji: Emoji?
    var start: Date?
    var art: String?

    init(_ j: JSON) {
        type = UInt8(truncatingIfNeeded: j["type"].uint ?? 0)
        name = j["name"].text
        details = j["details"].string
        state = j["state"].string
        if j["emoji"].exists { emoji = Emoji(j["emoji"]) }
        if let a = j["assets"]["large_image"].string {
            if a.hasPrefix("spotify:") { art = "https://i.scdn.co/image/" + a.dropFirst(8) } else if a.hasPrefix("mp:") { art = "\(Endpoint.media)/" + a.dropFirst(3) } else if a.allSatisfy(\.isNumber), j["application_id"].id != 0 { art = "\(Endpoint.cdn)/app-assets/\(j["application_id"].id)/\(a).png?size=96" }
        }
        if let s = j["timestamps"]["start"].uint { start = Date(timeIntervalSince1970: Double(s) / 1000) }
    }

    var summary: String {
        switch type {
        case 0: "Playing \(name)"
        case 1: "Streaming \(details ?? name)"
        case 2: "Listening to \(name)"
        case 3: "Watching \(name)"
        case 5: "Competing in \(name)"
        default: state ?? ""
        }
    }
}

struct Presence {
    var status: Status
    var mobile: Bool
    var activities: [Activity]

    init(_ j: JSON) {
        status = Status(j["status"].text)
        activities = j["activities"].map(Activity.init)
        mobile = j["client_status"]["mobile"].exists && !j["client_status"]["desktop"].exists && !j["client_status"]["web"].exists
        if status != .offline, activities.contains(where: { $0.type == 1 }) { status = .streaming }
    }

    var custom: Activity? { activities.first { $0.type == 4 } }
    var summary: String? {
        if let c = custom, let s = c.state, !s.isEmpty { return (c.emoji.map { $0.id == 0 ? $0.name + " " : "" } ?? "") + s }
        return activities.first { $0.type != 4 }?.summary ?? custom?.emoji.flatMap { $0.id == 0 ? $0.name : nil }
    }
}

enum RelationshipType: UInt8 { case none, friend, blocked, incoming, outgoing, implicit, ignored }

struct ReadState {
    var lastRead: Snowflake = 0
    var mentions: Int32 = 0
}

struct NotificationOverride {
    var muted = false
    var muteEnd: Date?
    var level: UInt8 = 3    // 0 all, 1 mentions, 2 nothing, 3 inherit
    var collapsed = false
    var flags: UInt32 = 0

    init() {}
    init(_ j: JSON) {
        muted = j["muted"].bool
        muteEnd = j["mute_config"]["end_time"].date
        level = UInt8(truncatingIfNeeded: j["message_notifications"].uint ?? 3)
        collapsed = j["collapsed"].bool
        flags = UInt32(truncatingIfNeeded: j["flags"].uint ?? 0)
    }

    var isMuted: Bool { muted && (muteEnd.map { $0 > Date() } ?? true) }
}

struct GuildSettings {
    var base = NotificationOverride()
    var suppressEveryone = false
    var suppressRoles = false
    var hideMuted = false
    var overrides: [Snowflake: NotificationOverride] = [:]

    init() {}
    init(_ j: JSON) {
        base = NotificationOverride(j)
        suppressEveryone = j["suppress_everyone"].bool
        suppressRoles = j["suppress_roles"].bool
        hideMuted = j["hide_muted_channels"].bool
        for o in j["channel_overrides"] { overrides[o["channel_id"].id] = NotificationOverride(o) }
    }
}

struct GuildFolder {
    var id: Int64
    var name: String
    var color: UInt32
    var guilds: [Snowflake]
    var isFolder: Bool { id != 0 }
}

struct Call {
    var ringing: [Snowflake]
    var voice: [Snowflake: VoiceState]
}

extension JSON {
    private static let isoFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let iso = ISO8601DateFormatter()

    /// Discord timestamps look like 2024-01-02T03:04:05.678000+00:00.
    var date: Date? {
        guard let s = string, s.utf8.count >= 19 else { return nil }
        // Hand-rolled for the common UTC form: formatters are slow and hold on to a lot of ICU state.
        let u = Array(s.utf8)
        func n(_ a: Int, _ len: Int) -> Int { u[a..<a + len].reduce(0) { $0 * 10 + Int($1) - 48 } }
        if s.hasSuffix("+00:00") || s.hasSuffix("Z") {
            var t = tm()
            t.tm_year = Int32(n(0, 4) - 1900); t.tm_mon = Int32(n(5, 2) - 1); t.tm_mday = Int32(n(8, 2))
            t.tm_hour = Int32(n(11, 2)); t.tm_min = Int32(n(14, 2)); t.tm_sec = Int32(n(17, 2))
            var fraction = 0.0
            if u.count > 23, u[19] == 0x2E { fraction = Double(n(20, 3)) / 1000 }
            return Date(timeIntervalSince1970: Double(timegm(&t)) + fraction)
        }
        return JSON.isoFraction.date(from: s) ?? JSON.iso.date(from: s)
    }
}
