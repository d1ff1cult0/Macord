import Foundation

struct Attachment {
    var id: Snowflake
    var filename: String
    var title: String?
    var url: String
    var proxyURL: String
    var contentType: String
    var about: String?
    var size: Int
    var width: Int
    var height: Int
    var duration: Double?
    var waveform: String?
    var isSpoiler: Bool

    init(_ j: JSON) {
        id = j["id"].id
        filename = j["filename"].text
        title = j["title"].string
        url = j["url"].text
        proxyURL = j["proxy_url"].string ?? j["url"].text
        contentType = j["content_type"].text
        about = j["description"].string
        size = j["size"].int ?? 0
        width = j["width"].int ?? 0
        height = j["height"].int ?? 0
        duration = j["duration_secs"].double
        waveform = j["waveform"].string
        isSpoiler = filename.hasPrefix("SPOILER_") || (j["flags"].int ?? 0) & 8 != 0
    }

    private var ext: String { (filename as NSString).pathExtension.lowercased() }
    var isImage: Bool { width > 0 && (contentType.hasPrefix("image/") || ["png", "jpg", "jpeg", "gif", "webp", "heic", "avif"].contains(ext)) }
    var isVideo: Bool { width > 0 && (contentType.hasPrefix("video/") || ["mp4", "mov", "webm", "m4v"].contains(ext)) }
    var isAudio: Bool { contentType.hasPrefix("audio/") || ["mp3", "m4a", "ogg", "wav", "flac", "aac", "opus"].contains(ext) }
    var isGIF: Bool { contentType == "image/gif" || ext == "gif" }
    var displayName: String {
        guard let title, !title.isEmpty else { return filename }
        return ext.isEmpty ? title : title + "." + ext
    }
}

struct EmbedMedia {
    var url: String
    var proxyURL: String
    var width: Int
    var height: Int
    init?(_ j: JSON) {
        guard let u = j["url"].string ?? j["proxy_url"].string else { return nil }
        url = u
        proxyURL = j["proxy_url"].string ?? u
        width = j["width"].int ?? 0
        height = j["height"].int ?? 0
    }
}

struct Embed {
    struct Field { var name: String; var value: String; var inline: Bool }
    var type: String
    var title: String?
    var text: String?
    var url: String?
    var color: UInt32?
    var provider: String?
    var author: String?
    var authorURL: String?
    var authorIcon: String?
    var footer: String?
    var footerIcon: String?
    var timestamp: Date?
    var image: EmbedMedia?
    var thumbnail: EmbedMedia?
    var video: EmbedMedia?
    var fields: [Field]

    init(_ j: JSON) {
        type = j["type"].string ?? "rich"
        title = j["title"].string
        text = j["description"].string
        url = j["url"].string
        color = j["color"].uint.map { UInt32(truncatingIfNeeded: $0) }
        provider = j["provider"]["name"].string
        author = j["author"]["name"].string
        authorURL = j["author"]["url"].string
        authorIcon = j["author"]["proxy_icon_url"].string
        footer = j["footer"]["text"].string
        footerIcon = j["footer"]["proxy_icon_url"].string
        timestamp = j["timestamp"].date
        image = EmbedMedia(j["image"])
        thumbnail = EmbedMedia(j["thumbnail"])
        video = EmbedMedia(j["video"])
        fields = j["fields"].map { Field(name: $0["name"].text, value: $0["value"].text, inline: $0["inline"].bool) }
    }
}

struct Reaction {
    var emoji: Emoji
    var count: Int
    var me: Bool
    init(emoji: Emoji, count: Int, me: Bool) { self.emoji = emoji; self.count = count; self.me = me }
    init(_ j: JSON) {
        emoji = Emoji(j["emoji"])
        count = j["count"].int ?? 1
        me = j["me"].bool
    }
}

final class Poll {
    struct Answer { var id: Int; var text: String; var emoji: Emoji?; var votes: Int; var mine: Bool }
    var question: String
    var answers: [Answer]
    var multiple: Bool
    var expiry: Date?
    var finalized: Bool

    init(_ j: JSON) {
        question = j["question"]["text"].text
        multiple = j["allow_multiselect"].bool
        expiry = j["expiry"].date
        finalized = j["results"]["is_finalized"].bool
        var counts: [Int: (Int, Bool)] = [:]
        for c in j["results"]["answer_counts"] { counts[c["id"].int ?? 0] = (c["count"].int ?? 0, c["me_voted"].bool) }
        answers = j["answers"].map {
            let id = $0["answer_id"].int ?? 0
            let m = $0["poll_media"]
            return Answer(id: id, text: m["text"].text, emoji: m["emoji"].exists ? Emoji(m["emoji"]) : nil, votes: counts[id]?.0 ?? 0, mine: counts[id]?.1 ?? false)
        }
    }

    var total: Int { answers.reduce(0) { $0 + $1.votes } }
    var closed: Bool { finalized || (expiry.map { $0 < Date() } ?? false) }
    var voted: Bool { answers.contains(where: \.mine) }
}

/// Buttons, menus and layout blocks from bots.
final class Component {
    struct Option { var label: String; var value: String; var about: String?; var emoji: Emoji?; var isDefault: Bool }
    /// 1 row, 2 button, 3 string menu, 4 text input, 5-8 entity menus, 9 section, 10 text,
    /// 11 thumbnail, 12 gallery, 13 file, 14 separator, 17 container, 18 label
    var type: Int
    var customID: String?
    var label: String?
    var content: String?
    var url: String?
    var emoji: Emoji?
    var style: Int
    var disabled: Bool
    var placeholder: String?
    var minValues: Int, maxValues: Int
    var required: Bool
    var color: UInt32?
    var options: [Option]
    var media: [EmbedMedia]
    var children: [Component]
    var accessory: Component?

    init(_ j: JSON) {
        type = j["type"].int ?? 0
        customID = j["custom_id"].string
        label = j["label"].string
        content = j["content"].string ?? j["value"].string ?? j["description"].string
        url = j["url"].string
        emoji = j["emoji"].exists ? Emoji(j["emoji"]) : nil
        style = j["style"].int ?? 1
        disabled = j["disabled"].bool
        placeholder = j["placeholder"].string
        minValues = j["min_values"].int ?? j["min_length"].int ?? (type == 4 ? 0 : 1)
        maxValues = j["max_values"].int ?? j["max_length"].int ?? (type == 4 ? 4000 : 1)
        required = !j["required"].isPresent || j["required"].bool
        color = j["accent_color"].uint.map { UInt32(truncatingIfNeeded: $0) }
        options = j["options"].map { Option(label: $0["label"].text, value: $0["value"].text, about: $0["description"].string, emoji: $0["emoji"].exists ? Emoji($0["emoji"]) : nil, isDefault: $0["default"].bool) }
        media = j["items"].compactMap { EmbedMedia($0["media"]) }
        if let m = EmbedMedia(j["media"]) ?? EmbedMedia(j["file"]) { media.append(m) }
        children = j["components"].map(Component.init)
        if j["component"].exists { children.append(Component(j["component"])) }
        if j["accessory"].exists { accessory = Component(j["accessory"]) }
    }
}

final class Message {
    enum Delivery: UInt8 { case sent, sending, failed }

    /// Parts most messages don't have.
    final class Extras {
        var attachments: [Attachment] = []
        var embeds: [Embed] = []
        var reactions: [Reaction] = []
        var stickers: [Sticker] = []
        var components: [Component] = []
        var mentions: [Snowflake] = []
        var mentionRoles: [Snowflake] = []
        var forwarded: Message?
        var poll: Poll?
        var command: String?
        var commandUser: User?
        var callEnded: Date?
        var threadID: Snowflake = 0
        var applicationID: Snowflake = 0
    }

    var id: Snowflake
    let channelID: Snowflake
    var guildID: Snowflake = 0
    var author: User
    var content: String
    var type: UInt8
    var flags: UInt32
    var edited: Date?
    var mentionsEveryone: Bool
    var pinned: Bool
    var delivery: Delivery = .sent
    var nonce: Snowflake = 0
    var referenceID: Snowflake = 0
    var referenceChannel: Snowflake = 0
    var reply: Message?
    var extras: Extras?

    init(_ j: JSON, channel: Snowflake = 0, store: Store, depth: Int = 0) {
        id = j["id"].id
        channelID = j["channel_id"].exists ? j["channel_id"].id : channel
        guildID = j["guild_id"].id
        if j["webhook_id"].exists, !j["interaction_metadata"].exists, !j["interaction"].exists {
            // Every webhook message can carry its own name and picture, so these are not shared.
            author = User(j["author"])
            author.isWebhook = true
        } else {
            author = j["author"].exists ? store.intern(j["author"]) : store.unknownUser
        }
        content = j["content"].text
        type = UInt8(truncatingIfNeeded: j["type"].uint ?? 0)
        flags = UInt32(truncatingIfNeeded: j["flags"].uint ?? 0)
        edited = j["edited_timestamp"].date
        mentionsEveryone = j["mention_everyone"].bool
        pinned = j["pinned"].bool
        nonce = j["nonce"].uint ?? 0
        referenceID = j["message_reference"]["message_id"].id
        referenceChannel = j["message_reference"]["channel_id"].id
        if depth == 0, j["referenced_message"].exists { reply = Message(j["referenced_message"], channel: channelID, store: store, depth: 1) }

        let e = Extras()
        e.attachments = j["attachments"].map(Attachment.init)
        e.embeds = j["embeds"].map(Embed.init)
        e.reactions = j["reactions"].map(Reaction.init)
        e.stickers = j["sticker_items"].map(Sticker.init)
        e.components = j["components"].map(Component.init)
        e.mentions = j["mentions"].map { store.intern($0).id }
        e.mentionRoles = j["mention_roles"].map(\.id)
        e.applicationID = j["application_id"].id
        if j["poll"].exists { e.poll = Poll(j["poll"]) }
        if j["interaction"].exists {
            e.command = j["interaction"]["name"].string
            e.commandUser = store.intern(j["interaction"]["user"])
        } else if j["interaction_metadata"].exists {
            e.command = j["interaction_metadata"]["name"].string
            e.commandUser = store.intern(j["interaction_metadata"]["user"])
        }
        e.callEnded = j["call"]["ended_timestamp"].date
        if j["thread"].exists {
            e.threadID = j["thread"]["id"].id
            store.noteThread(j["thread"])
        }
        if depth == 0, let snapshot = j["message_snapshots"].first(where: { _ in true }) {
            e.forwarded = Message(snapshot["message"], channel: channelID, store: store, depth: 1)
            e.forwarded!.id = referenceID
        }
        if !(e.attachments.isEmpty && e.embeds.isEmpty && e.reactions.isEmpty && e.stickers.isEmpty && e.components.isEmpty && e.mentions.isEmpty
             && e.mentionRoles.isEmpty && e.poll == nil && e.command == nil && e.commandUser == nil && e.callEnded == nil && e.threadID == 0 && e.forwarded == nil && e.applicationID == 0) {
            extras = e
        }
    }

    /// A message the user just sent, shown before the server confirms it.
    init(sending content: String, channel: Snowflake, author: User, nonce: Snowflake, reply: Message?) {
        id = nonce
        self.nonce = nonce
        channelID = channel
        self.author = author
        self.content = content
        type = reply == nil ? 0 : 19
        flags = 0
        mentionsEveryone = false
        pinned = false
        self.reply = reply
        referenceID = reply?.id ?? 0
        delivery = .sending
    }

    var date: Date { id.date }
    var attachments: [Attachment] { extras?.attachments ?? [] }
    var embeds: [Embed] { flags & 4 != 0 ? [] : extras?.embeds ?? [] }
    var reactions: [Reaction] { extras?.reactions ?? [] }
    var stickers: [Sticker] { extras?.stickers ?? [] }
    var isVoiceMessage: Bool { flags & (1 << 13) != 0 }
    var isEphemeral: Bool { flags & (1 << 6) != 0 }
    var isLoading: Bool { flags & (1 << 7) != 0 }
    var isSystem: Bool { !(type == 0 || type == 19 || type == 20 || type == 23) }

    func react(_ emoji: Emoji, me: Bool, delta: Int) {
        let e = extras ?? Extras()
        extras = e
        if let i = e.reactions.firstIndex(where: { $0.emoji == emoji }) {
            if me, e.reactions[i].me == (delta > 0) { return }  // our own change, already applied
            e.reactions[i].count += delta
            if me { e.reactions[i].me = delta > 0 }
            if e.reactions[i].count <= 0 { e.reactions.remove(at: i) }
        } else if delta > 0 {
            e.reactions.append(Reaction(emoji: emoji, count: delta, me: me))
        }
    }
}
