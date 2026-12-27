import AppKit

/// Everything a message row can do when clicked.
enum Hit {
    case profile(User), image(Int), embedImage(EmbedMedia), video(String, CGSize), file(Attachment), audio(Attachment)
    case reveal(Snowflake), reaction(Emoji), addReaction, jump(guild: Snowflake, channel: Snowflake, message: Snowflake)
    case link(String), button(Component), menu(Component), vote(Int), clearVote, thread(Snowflake), retry, dismiss, joinCall
}

/// One message, measured and positioned for a given width. Nothing here is a view.
final class RowLayout {
    struct Shape { var rect: CGRect; var radius: CGFloat; var fill: NSColor?; var stroke: NSColor? = nil }
    struct Label { var text: String; var rect: CGRect; var font: NSFont; var color: NSColor; var align: NSTextAlignment = .left }
    struct Symbol { var name: String; var rect: CGRect; var size: CGFloat; var color: NSColor }
    struct Picture { var url: String; var rect: CGRect; var radius: CGFloat; var pixels: Int; var animated = false; var fill = true; var covered = false; var motion: String? = nil }
    struct Text { var block: TextBlock; var origin: CGPoint; var selectable = true; var revealKey: Snowflake = 0 }
    struct Target { var rect: CGRect; var hit: Hit; var tip: String? = nil }
    struct Audio { var attachment: Attachment; var rect: CGRect }

    var height: CGFloat = 0
    /// Where the hover highlight starts, below any date header.
    var top: CGFloat = 0
    var shapes: [Shape] = []
    var labels: [Label] = []
    var symbols: [Symbol] = []
    var pictures: [Picture] = []
    var texts: [Text] = []
    var targets: [Target] = []
    var audio: [Audio] = []
    var highlight = false
    var compact = false
    var hoverTime: Date?
}

struct RowBuilder {
    static let gutter: CGFloat = 66
    static let avatar: CGFloat = 38
    static let maxMedia: CGFloat = 420

    let store: Store
    let width: CGFloat
    let dark: Bool
    let guild: Guild?
    let revealed: [Snowflake: Set<Int>]
    var l = RowLayout()
    private var y: CGFloat = 0
    private var x = RowBuilder.gutter
    private var right: CGFloat { width - 20 }
    private var room: CGFloat { max(80, right - x) }

    init(store: Store, width: CGFloat, dark: Bool, guild: Guild?, revealed: [Snowflake: Set<Int>]) {
        self.store = store; self.width = width; self.dark = dark; self.guild = guild; self.revealed = revealed
    }

    private func context(_ m: Message?, size: CGFloat = 0, color: NSColor = Theme.text, jumbo: Bool = true, key: Snowflake? = nil) -> Markdown.Context {
        Markdown.Context(store: store, guild: guild?.id ?? 0, size: size, color: color, links: true, jumbo: jumbo, revealed: revealed[key ?? m?.id ?? 0] ?? [])
    }

    static func groups(_ a: Message?, _ b: Message) -> Bool {
        guard let a, !a.isSystem, !b.isSystem, a.author.id == b.author.id, a.author.isWebhook == b.author.isWebhook, a.author.name == b.author.name, b.reply == nil, b.referenceID == 0 || b.extras?.forwarded != nil,
              b.extras?.commandUser == nil, b.date.timeIntervalSince(a.date) < 420 else { return false }
        return Calendar.current.isDate(a.date, inSameDayAs: b.date)
    }

    mutating func build(_ m: Message, previous: Message?, isFirstNew: Bool, standalone: Bool = false) -> RowLayout {
        let newDay = !standalone && (previous.map { !Calendar.current.isDate($0.date, inSameDayAs: m.date) } ?? true)
        if newDay || isFirstNew { separator(newDay ? Theme.day(m.date) : nil, new: isFirstNew) }
        let compact = !standalone && !isFirstNew && RowBuilder.groups(previous, m)
        l.compact = compact
        l.top = y
        y += compact ? 2 : 10
        if standalone, let c = store.channels[m.channelID] {
            // Search results and inbox entries say where they're from.
            label((c.guildID == 0 ? "" : "#") + store.title(c) + (guild == nil && c.guildID != 0 ? " · \(store.guilds[c.guildID]?.name ?? "")" : ""), CGRect(x: x, y: y, width: room, height: 16), Theme.font(-2.5, .semibold), Theme.secondary)
            y += 18
        }
        l.highlight = !standalone && store.mentionsMe(m)

        if m.isSystem, m.type != 21, m.type != 46 { system(m) } else {
            if !compact { reply(m); header(m) } else { l.hoverTime = m.date }
            content(m)
        }
        if m.delivery == .failed {
            text("Couldn't send this message.", Theme.font(-2), Theme.danger)
            let r = CGRect(x: x + 170, y: y - 18, width: 40, height: 16)
            label("Retry", r, Theme.font(-2, .medium), .controlAccentColor)
            l.targets.append(.init(rect: r, hit: .retry))
            let d = CGRect(x: x + 215, y: y - 18, width: 50, height: 16)
            label("Delete", d, Theme.font(-2, .medium), .controlAccentColor)
            l.targets.append(.init(rect: d, hit: .dismiss))
        }
        if m.isEphemeral {
            let r = CGRect(x: x, y: y + 2, width: room, height: 16)
            l.symbols.append(.init(name: "eye", rect: CGRect(x: r.minX, y: r.minY, width: 14, height: 16), size: 10, color: Theme.tertiary))
            label("Only you can see this", r.offsetBy(dx: 18, dy: 0), Theme.font(-2.5), Theme.tertiary)
            y += 20
        }
        y += 2
        l.height = ceil(y)
        return l
    }

    // MARK: Pieces

    private mutating func label(_ s: String, _ r: CGRect, _ f: NSFont, _ c: NSColor, _ a: NSTextAlignment = .left) { l.labels.append(.init(text: s, rect: r, font: f, color: c, align: a)) }

    private mutating func text(_ s: String, _ f: NSFont, _ c: NSColor) {
        let b = TextBlock(NSAttributedString(string: s, attributes: [.font: f, .foregroundColor: c]), width: room)
        l.texts.append(.init(block: b, origin: CGPoint(x: x, y: y), selectable: false))
        y += b.size.height + 2
    }

    private mutating func separator(_ day: String?, new: Bool) {
        let h: CGFloat = 36
        let color = new ? Theme.danger : Theme.tertiary
        let f = Theme.font(-2.5, .semibold)
        let s = day ?? ""
        let w = s.isEmpty ? 0 : s.size(f).width + 20
        let mid = y + h / 2 + 2
        let line = new ? Theme.danger.withAlphaComponent(0.5) : NSColor.separatorColor
        let end = new ? right - 38 : right
        l.shapes.append(.init(rect: CGRect(x: 16, y: mid, width: (width - w) / 2 - 16, height: 1), radius: 0, fill: line))
        l.shapes.append(.init(rect: CGRect(x: (width + w) / 2, y: mid, width: end - (width + w) / 2, height: 1), radius: 0, fill: line))
        if !s.isEmpty { label(s, CGRect(x: (width - w) / 2, y: mid - 8, width: w, height: 16), f, color, .center) }
        if new {
            l.shapes.append(.init(rect: CGRect(x: right - 36, y: mid - 8, width: 36, height: 16), radius: 8, fill: Theme.danger))
            label("New", CGRect(x: right - 36, y: mid - 7, width: 36, height: 14), .systemFont(ofSize: 10, weight: .bold), .white, .center)
        }
        y += h
    }

    private mutating func reply(_ m: Message) {
        let bar = NSColor.tertiaryLabelColor
        if m.type == 19 {
            let r = CGRect(x: x, y: y, width: room, height: 18)
            l.symbols.append(.init(name: "arrow.turn.up.right", rect: CGRect(x: x - 30, y: y + 2, width: 22, height: 16), size: 10, color: bar))
            if let q = m.reply {
                avatarPicture(q.author, CGRect(x: x, y: y + 1, width: 16, height: 16))
                let f = Theme.font(-2, .medium)
                let name = store.name(q.author, in: guild?.id ?? 0)
                let w = min(180, ceil(name.size(f).width) + 1)
                label(name, CGRect(x: x + 21, y: y + 1, width: w, height: 17), f, nameColor(q.author) ?? Theme.secondary)
                let preview = RowBuilder.preview(q, store, guild: guild?.id ?? 0)
                label(preview, CGRect(x: x + 27 + w, y: y + 1, width: max(0, room - w - 27), height: 17), Theme.font(-2), Theme.secondary)
                l.targets.append(.init(rect: r, hit: .jump(guild: guild?.id ?? 0, channel: m.channelID, message: q.id)))
            } else {
                label("Original message was deleted", r, Theme.font(-2), Theme.tertiary)
            }
            y += 21
        } else if let u = m.extras?.commandUser, m.type == 20 || m.type == 23 {
            avatarPicture(u, CGRect(x: x, y: y + 1, width: 16, height: 16))
            let used = m.extras?.command.map { " used \(m.type == 20 ? "/" : "")\($0)" } ?? " used an app"
            label(store.name(u, in: guild?.id ?? 0) + used, CGRect(x: x + 21, y: y + 1, width: room - 21, height: 17), Theme.font(-2), Theme.secondary)
            l.targets.append(.init(rect: CGRect(x: x, y: y, width: 200, height: 18), hit: .profile(u)))
            y += 21
        }
    }

    static func preview(_ m: Message, _ store: Store, guild: Snowflake) -> String {
        if let f = m.extras?.forwarded { return "Forwarded: " + preview(f, store, guild: guild) }
        let s = Markdown.plain(m.content, store, guild: guild)
        if !s.isEmpty { return s }
        if m.isVoiceMessage { return "Voice message" }
        if let a = m.attachments.first { return m.attachments.count > 1 ? "\(m.attachments.count) attachments" : a.isImage ? "Image" : a.isVideo ? "Video" : a.filename }
        if let k = m.stickers.first { return "Sticker: \(k.name)" }
        if let p = m.extras?.poll { return "Poll: \(p.question)" }
        if let e = m.embeds.first { return e.title ?? e.text.map { Markdown.plain($0, store, guild: guild) } ?? "Embed" }
        if m.isSystem { return systemText(m, store).1 }
        return m.extras?.components.isEmpty ?? true ? "" : "Interactive message"
    }

    private func nameColor(_ u: User) -> NSColor? { guild.flatMap { Theme.readable($0.color(of: u.id), dark: dark) } }

    private mutating func avatarPicture(_ u: User, _ r: CGRect) {
        let member = guild?.members[u.id]
        let url = CDN.avatar(u, member: member, guild: guild?.id ?? 0)
        if let url { l.pictures.append(.init(url: url, rect: r, radius: r.width / 2, pixels: CDN.avatarPixels)) } else { placeholder(u, r) }
    }

    private mutating func placeholder(_ u: User, _ r: CGRect) {
        l.shapes.append(.init(rect: r, radius: r.width / 2, fill: Theme.placeholders[u.placeholder % 6].withAlphaComponent(0.85)))
        let size = r.width * 0.45
        label(String(u.name.prefix(1)).uppercased(), CGRect(x: r.minX, y: r.midY - size * 0.62, width: r.width, height: size * 1.3), .systemFont(ofSize: size, weight: .semibold), .white, .center)
    }

    private mutating func header(_ m: Message) {
        let a = CGRect(x: 16, y: y + 1, width: RowBuilder.avatar, height: RowBuilder.avatar)
        avatarPicture(m.author, a)
        l.targets.append(.init(rect: a, hit: .profile(m.author)))
        let f = Theme.font(0.5, .semibold)
        let name = store.name(m.author, in: guild?.id ?? 0)
        let h = ceil(f.boundingRectForFont.height)
        let w = min(room * 0.6, ceil(name.size(f).width) + 1)
        let r = CGRect(x: x, y: y, width: w, height: h)
        label(name, r, f, nameColor(m.author) ?? Theme.text)
        l.targets.append(.init(rect: r, hit: .profile(m.author)))
        var nx = r.maxX + 6
        if m.author.isBot || m.author.isWebhook {
            let t = m.author.isWebhook ? "WEBHOOK" : m.author.isVerifiedBot ? "✓ APP" : "APP"
            let tf = NSFont.systemFont(ofSize: 9, weight: .bold)
            let tw = t.size(tf).width + 9
            l.shapes.append(.init(rect: CGRect(x: nx, y: r.midY - 7, width: tw, height: 14), radius: 4, fill: Theme.strongFill))
            label(t, CGRect(x: nx, y: r.midY - 6, width: tw, height: 12), tf, Theme.secondary, .center)
            nx += tw + 6
        }
        label(Theme.stamp(m.date), CGRect(x: nx, y: r.midY - 7, width: 180, height: 15), Theme.font(-3), Theme.tertiary)
        y += h + 1
    }

    private mutating func content(_ m: Message, nested: Bool = false) {
        let pending = m.delivery == .sending
        // A bare link to a GIF or picture shows only the picture.
        let bare = m.embeds.count == 1 && ["gifv", "image"].contains(m.embeds[0].type) && m.embeds[0].url == m.content.trimmingCharacters(in: .whitespacesAndNewlines)
        if !m.content.isEmpty, !bare {
            let blocks = Markdown.blocks(m.content, context(m, color: pending ? Theme.secondary : Theme.text))
            self.blocks(blocks, key: m.id)
        } else if m.isLoading { text("Thinking…", Theme.font(), Theme.secondary) }
        if m.type == 21, m.content.isEmpty, let q = m.reply { content(q, nested: true) }
        if m.edited != nil, !nested, m.type != 21 { edited() }
        if let f = m.extras?.forwarded {
            let start = y
            x += 12
            l.symbols.append(.init(name: "arrowshape.turn.up.right", rect: CGRect(x: x, y: y, width: 14, height: 16), size: 10, color: Theme.tertiary))
            label("Forwarded", CGRect(x: x + 18, y: y, width: 100, height: 16), Theme.font(-2).adding(.italic), Theme.tertiary)
            y += 19
            content(f, nested: true)
            let source = store.channels[m.referenceChannel]
            if let c = source {
                let s = (c.guildID != 0 ? "#" : "") + store.title(c) + "  ·  " + Theme.stamp(f.date)
                let r = CGRect(x: x, y: y + 1, width: room, height: 16)
                label(s, r, Theme.font(-2.5), Theme.secondary)
                l.targets.append(.init(rect: r, hit: .jump(guild: c.guildID, channel: c.id, message: f.id)))
                y += 19
            }
            x -= 12
            l.shapes.append(.init(rect: CGRect(x: x, y: start, width: 3, height: y - start), radius: 1.5, fill: NSColor.separatorColor))
        }
        attachments(m)
        if !m.embeds.isEmpty { embeds(m) }
        for s in m.stickers {
            y += 4
            if s.format == 3 {
                file("face.smiling", s.name, "Animated sticker", nil)
            } else {
                l.pictures.append(.init(url: CDN.sticker(s), rect: CGRect(x: x, y: y, width: 150, height: 150), radius: 0, pixels: 300, animated: s.format != 1, fill: false))
                y += 152
            }
        }
        if let p = m.extras?.poll { poll(p, m) }
        if let c = m.extras?.components, !c.isEmpty { components(c, m) }
        if !m.reactions.isEmpty { reactions(m) }
        if let t = m.extras?.threadID, t != 0, let c = store.channels[t] {
            y += 4
            let n = Int(c.thread?.messageCount ?? 0)
            let w = min(room, 380)
            let r = CGRect(x: x, y: y, width: w, height: 40)
            l.shapes.append(.init(rect: r, radius: 10, fill: Theme.fill))
            l.symbols.append(.init(name: "bubble.left.and.bubble.right", rect: CGRect(x: x + 8, y: y, width: 24, height: 40), size: 13, color: Theme.secondary))
            label(c.name, CGRect(x: x + 40, y: y + 5, width: w - 52, height: 16), Theme.font(-1, .semibold), Theme.text)
            label(n == 1 ? "1 message" : "\(n) messages", CGRect(x: x + 40, y: y + 21, width: w - 52, height: 15), Theme.font(-2.5), Theme.secondary)
            l.targets.append(.init(rect: r, hit: .thread(t)))
            y += 42
        }
    }

    private mutating func edited() {
        let a: [NSAttributedString.Key: Any] = [.font: Theme.font(-4), .foregroundColor: Theme.tertiary]
        guard let last = l.texts.last, last.selectable, last.origin.x == x, abs(last.origin.y + last.block.size.height + 2 - y) < 3 else { text("(edited)", Theme.font(-4), Theme.tertiary); return }
        let s = NSMutableAttributedString(attributedString: last.block.string)
        s.append(NSAttributedString(string: "  (edited)", attributes: a))
        let b = TextBlock(s, width: room)
        l.texts[l.texts.count - 1].block = b
        y = last.origin.y + b.size.height + 2
    }

    private mutating func blocks(_ list: [Block], key: Snowflake) {
        for b in list {
            switch b {
            case .text(let s):
                let t = TextBlock(s, width: room)
                l.texts.append(.init(block: t, origin: CGPoint(x: x, y: y), revealKey: key))
                y += t.size.height + 2
            case .code(let s, let language):
                y += 3
                let w = min(room, 640)
                let t = TextBlock(Highlighter.highlight(s, language: language), width: w - 20)
                l.shapes.append(.init(rect: CGRect(x: x, y: y, width: w, height: t.size.height + 16), radius: 8, fill: Theme.fill, stroke: .separatorColor))
                l.texts.append(.init(block: t, origin: CGPoint(x: x + 10, y: y + 8)))
                y += t.size.height + 20
            case .quote(let inner):
                let start = y
                x += 13
                blocks(inner, key: key)
                x -= 13
                l.shapes.append(.init(rect: CGRect(x: x, y: start + 1, width: 3, height: max(4, y - start - 3)), radius: 1.5, fill: .tertiaryLabelColor))
                y += 1
            }
        }
    }

    // MARK: Media

    private static func fit(_ w: Int, _ h: Int, _ maxW: CGFloat, _ maxH: CGFloat) -> CGSize {
        guard w > 0, h > 0 else { return CGSize(width: min(maxW, 300), height: min(maxH, 200)) }
        let s = min(1, maxW / CGFloat(w), maxH / CGFloat(h))
        return CGSize(width: max(24, floor(CGFloat(w) * s)), height: max(24, floor(CGFloat(h) * s)))
    }

    private mutating func picture(_ proxy: String, _ r: CGRect, radius: CGFloat = 10, animated: Bool = false, covered: Bool = false, motion: String? = nil) {
        let w = Int(r.width * 2), h = Int(r.height * 2)
        l.pictures.append(.init(url: animated ? proxy : CDN.resized(proxy, w, h), rect: r, radius: radius, pixels: max(w, h), animated: animated, covered: covered, motion: motion))
    }

    private mutating func attachments(_ m: Message) {
        let list = m.attachments
        guard !list.isEmpty else { return }
        let hiddenKey = revealed[m.id] ?? []
        let visual = list.enumerated().filter { $0.element.isImage || $0.element.isVideo }
        if !visual.isEmpty {
            y += 4
            let maxW = min(room, RowBuilder.maxMedia)
            if visual.count == 1 {
                let (i, a) = visual[0]
                media(a, i, CGRect(origin: CGPoint(x: x, y: y), size: RowBuilder.fit(a.width, a.height, maxW, 340)), hiddenKey, m)
                y += l.pictures.last!.rect.height + 4
            } else {
                // A simple grid: pairs, then threes.
                let columns = visual.count == 2 || visual.count == 4 ? 2 : 3
                let gap: CGFloat = 4
                var i = 0
                while i < visual.count {
                    let n = i == 0 && visual.count % columns != 0 ? visual.count % columns : min(columns, visual.count - i)
                    let w = floor((maxW - gap * CGFloat(n - 1)) / CGFloat(n))
                    let h = n == 1 ? 220 : min(w, columns == 2 ? 200 : 140)
                    for k in 0..<n { media(visual[i + k].element, visual[i + k].offset, CGRect(x: x + CGFloat(k) * (w + gap), y: y, width: w, height: h), hiddenKey, m) }
                    y += h + gap
                    i += n
                }
            }
        }
        for a in list where !a.isImage && !a.isVideo {
            y += 4
            if a.isAudio {
                let r = CGRect(x: x, y: y, width: min(room, 340), height: 48)
                l.shapes.append(.init(rect: r, radius: 14, fill: Theme.fill))
                l.audio.append(.init(attachment: a, rect: r))
                l.targets.append(.init(rect: r, hit: .audio(a)))
                y += 50
            } else {
                file(icon(a), a.displayName, ByteCountFormatter.string(fromByteCount: Int64(a.size), countStyle: .file), .file(a))
            }
        }
    }

    private mutating func media(_ a: Attachment, _ i: Int, _ r: CGRect, _ shown: Set<Int>, _ m: Message) {
        let covered = a.isSpoiler && !shown.contains(-1 - i)
        let animated = a.isGIF && !covered && a.size < 12 << 20
        l.shapes.append(.init(rect: r, radius: 10, fill: Theme.fill))
        picture(a.proxyURL, r, animated: animated, covered: covered)
        if covered {
            l.targets.append(.init(rect: r, hit: .reveal(m.id), tip: "Show spoiler"))
        } else if a.isVideo {
            l.targets.append(.init(rect: r, hit: .video(a.url, CGSize(width: a.width, height: a.height)), tip: a.about))
            playBadge(r)
        } else {
            l.targets.append(.init(rect: r, hit: .image(i), tip: a.about))
        }
    }

    private mutating func playBadge(_ r: CGRect) { l.pictures[l.pictures.count - 1].motion = "" ; _ = r }

    private func icon(_ a: Attachment) -> String {
        switch (a.filename as NSString).pathExtension.lowercased() {
        case "zip", "rar", "7z", "gz", "tar": "doc.zipper"
        case "pdf": "doc.richtext"
        case "swift", "js", "ts", "py", "c", "cpp", "rs", "go", "json", "html", "css", "sh": "chevron.left.forwardslash.chevron.right"
        case "txt", "md", "log": "doc.text"
        default: "doc"
        }
    }

    private mutating func file(_ symbol: String, _ name: String, _ detail: String, _ hit: Hit?) {
        let w = min(room, 340)
        let r = CGRect(x: x, y: y, width: w, height: 48)
        l.shapes.append(.init(rect: r, radius: 14, fill: Theme.fill))
        l.symbols.append(.init(name: symbol, rect: CGRect(x: x + 8, y: y, width: 32, height: 48), size: 18, color: Theme.secondary))
        label(name, CGRect(x: x + 48, y: y + 7, width: w - 90, height: 17), Theme.font(-1, .medium), hit == nil ? Theme.text : .linkColor)
        label(detail, CGRect(x: x + 48, y: y + 25, width: w - 90, height: 15), Theme.font(-3), Theme.secondary)
        if let hit {
            l.symbols.append(.init(name: "arrow.down.circle", rect: CGRect(x: r.maxX - 38, y: y, width: 30, height: 48), size: 16, color: Theme.secondary))
            l.targets.append(.init(rect: r, hit: hit, tip: "Download"))
        }
        y += 50
    }

    // MARK: Embeds

    private mutating func embeds(_ m: Message) {
        for e in m.embeds {
            y += 4
            if e.type == "gifv" || e.type == "image", let i = e.thumbnail ?? e.image {
                let r = CGRect(origin: CGPoint(x: x, y: y), size: RowBuilder.fit(i.width, i.height, min(room, RowBuilder.maxMedia), 300))
                l.shapes.append(.init(rect: r, radius: 10, fill: Theme.fill))
                if e.type == "gifv", let v = e.video { picture(i.proxyURL, r, motion: v.proxyURL) } else { picture(i.proxyURL, r, animated: i.url.lowercased().contains(".gif")) }
                l.targets.append(.init(rect: r, hit: e.type == "gifv" ? .link(e.url ?? i.url) : .embedImage(i)))
                y += r.height + 2
                continue
            }
            if e.type == "video", e.provider == nil, let v = e.video, e.title == nil {
                let r = CGRect(origin: CGPoint(x: x, y: y), size: RowBuilder.fit(v.width, v.height, min(room, RowBuilder.maxMedia), 300))
                l.shapes.append(.init(rect: r, radius: 10, fill: Theme.fill))
                if let t = e.thumbnail { picture(t.proxyURL, r) } else { picture(v.proxyURL, r) }
                playBadge(r)
                l.targets.append(.init(rect: r, hit: .video(v.proxyURL, CGSize(width: v.width, height: v.height))))
                y += r.height + 2
                continue
            }
            if e.type == "poll_result" { pollResult(e); continue }
            card(e, m)
        }
    }

    private mutating func card(_ e: Embed, _ m: Message) {
        let outer = x
        let top = y
        let width = min(room, 460)
        let at = l.shapes.count
        let big = e.image ?? (["video", "article"].contains(e.type) || (e.thumbnail?.width ?? 0) > 400 ? e.thumbnail : nil)
        let small = big == nil || e.image != nil ? e.thumbnail : nil
        x += 14
        y += 10
        let full = width - 26
        let inner = small == nil ? full : full - 84
        func put(_ s: NSAttributedString, _ b: inout RowBuilder, key: Snowflake? = nil, width: CGFloat, dx: CGFloat = 0) -> CGFloat {
            let t = TextBlock(s, width: width)
            b.l.texts.append(.init(block: t, origin: CGPoint(x: b.x + dx, y: b.y), revealKey: key ?? 0))
            return t.size.height
        }
        if let p = e.provider { y += put(NSAttributedString(string: p, attributes: [.font: Theme.font(-3), .foregroundColor: Theme.secondary]), &self, width: inner) + 3 }
        if let a = e.author {
            var dx: CGFloat = 0
            if let i = e.authorIcon { l.pictures.append(.init(url: CDN.resized(i, 40, 40), rect: CGRect(x: x, y: y, width: 18, height: 18), radius: 9, pixels: 40)); dx = 24 }
            var attrs: [NSAttributedString.Key: Any] = [.font: Theme.font(-1.5, .semibold), .foregroundColor: Theme.text]
            if let u = e.authorURL { attrs[.action] = TextAction.link(u) }
            y += max(dx > 0 ? 18 : 0, put(NSAttributedString(string: a, attributes: attrs), &self, width: inner - dx, dx: dx)) + 4
        }
        if let t = e.title {
            var c = context(m, size: 0.5, color: e.url == nil ? Theme.text : .linkColor, jumbo: false)
            c.links = false
            let s = NSMutableAttributedString(attributedString: Markdown.inline(t, c))
            let all = NSRange(location: 0, length: s.length)
            s.addAttribute(.font, value: Theme.font(0.5, .semibold), range: all)
            if let u = e.url { s.addAttribute(.action, value: TextAction.link(u), range: all) }
            y += put(s, &self, width: inner) + 4
        }
        if let d = e.text {
            let saved = x
            let limit = right
            // Measure against the card, not the row.
            var sub = RowBuilder(store: store, width: x + inner + 20, dark: dark, guild: guild, revealed: revealed)
            sub.x = x; sub.y = y
            sub.blocks(Markdown.blocks(e.type == "rich" ? d : String(d.prefix(350)), context(m, size: -1, jumbo: false)), key: m.id)
            merge(sub)
            _ = (saved, limit)
            y += 3
        }
        // Inline fields sit up to three across.
        var i = 0
        while i < e.fields.count {
            var row = [e.fields[i]]
            if e.fields[i].inline { while row.count < 3, i + row.count < e.fields.count, e.fields[i + row.count].inline { row.append(e.fields[i + row.count]) } }
            let w = (inner - CGFloat(row.count - 1) * 10) / CGFloat(row.count)
            var tallest: CGFloat = 0
            for (k, f) in row.enumerated() {
                var sub = RowBuilder(store: store, width: x + CGFloat(k) * (w + 10) + w + 20, dark: dark, guild: guild, revealed: revealed)
                sub.x = x + CGFloat(k) * (w + 10); sub.y = y + 4
                let s = NSMutableAttributedString(attributedString: Markdown.inline(f.name, context(m, size: -1.5, jumbo: false)))
                s.addAttribute(.font, value: Theme.font(-1.5, .semibold), range: NSRange(location: 0, length: s.length))
                sub.blocks([.text(s)] + Markdown.blocks(f.value, context(m, size: -1.5, jumbo: false)), key: m.id)
                merge(sub, advance: false)
                tallest = max(tallest, sub.y - y)
            }
            y += tallest + 2
            i += row.count
        }
        if let t = small {
            let r = CGRect(x: x + full - 72, y: top + 12, width: 72, height: 72)
            picture(t.proxyURL, r, radius: 8)
            l.targets.append(.init(rect: r, hit: .embedImage(t)))
            y = max(y, r.maxY + 2)
        }
        if let b = big {
            y += 4
            let r = CGRect(origin: CGPoint(x: x, y: y), size: RowBuilder.fit(b.width, b.height, full, 300))
            picture(b.proxyURL, r, radius: 8)
            if e.type == "video" {
                playBadge(r)
                let direct = e.video.flatMap { $0.proxyURL.contains("discordapp") ? $0 : nil }
                l.targets.append(.init(rect: r, hit: direct.map { .video($0.proxyURL, CGSize(width: $0.width, height: $0.height)) } ?? .link(e.url ?? b.url)))
            } else { l.targets.append(.init(rect: r, hit: .embedImage(b))) }
            y += r.height + 4
        }
        if e.footer != nil || e.timestamp != nil {
            y += 3
            var dx: CGFloat = 0
            if let i = e.footerIcon { l.pictures.append(.init(url: CDN.resized(i, 32, 32), rect: CGRect(x: x, y: y, width: 15, height: 15), radius: 7.5, pixels: 32)); dx = 20 }
            let s = [e.footer, e.timestamp.map(Theme.stamp)].compactMap { $0 }.joined(separator: "  ·  ")
            y += max(dx > 0 ? 15 : 0, put(NSAttributedString(string: s, attributes: [.font: Theme.font(-3), .foregroundColor: Theme.secondary]), &self, width: full - dx, dx: dx))
        }
        y += 10
        x = outer
        l.shapes.insert(.init(rect: CGRect(x: x, y: top, width: width, height: y - top), radius: 12, fill: Theme.fill), at: at)
        let tint = e.color.flatMap(Theme.color) ?? NSColor.tertiaryLabelColor
        l.shapes.insert(.init(rect: CGRect(x: x + 5, y: top + 10, width: 3, height: y - top - 20), radius: 1.5, fill: tint), at: at + 1)
        y += 2
    }

    private mutating func merge(_ o: RowBuilder, advance: Bool = true) {
        l.shapes += o.l.shapes; l.labels += o.l.labels; l.symbols += o.l.symbols; l.pictures += o.l.pictures; l.texts += o.l.texts; l.targets += o.l.targets; l.audio += o.l.audio
        if advance { y = o.y }
    }

    private mutating func pollResult(_ e: Embed) {
        func f(_ n: String) -> String { e.fields.first { $0.name == n }?.value ?? "" }
        let winner = f("victor_answer_text")
        file("chart.bar", winner.isEmpty ? "The poll ended in a tie" : "“\(winner)” won the poll", "\(f("victor_answer_votes").isEmpty ? "0" : f("victor_answer_votes")) of \(f("total_votes")) votes · \(f("poll_question_text"))", nil)
    }

    // MARK: Polls, buttons, reactions

    private mutating func poll(_ p: Poll, _ m: Message) {
        y += 4
        let top = y, at = l.shapes.count, outer = x
        let width = min(room, 400)
        x += 14; y += 12
        let q = TextBlock(Markdown.inline(p.question, context(m, size: 1, jumbo: false)), width: width - 28)
        l.texts.append(.init(block: q, origin: CGPoint(x: x, y: y)))
        y += q.size.height + 2
        let results = p.closed || p.voted
        label(p.closed ? "Final results" : p.multiple ? "Choose one or more" : "Choose one", CGRect(x: x, y: y, width: 200, height: 15), Theme.font(-3), Theme.secondary)
        y += 22
        let total = max(1, p.total), best = p.answers.map(\.votes).max() ?? 0
        for a in p.answers {
            let r = CGRect(x: x, y: y, width: width - 28, height: 36)
            l.shapes.append(.init(rect: r, radius: 10, fill: Theme.fill, stroke: a.mine ? .controlAccentColor : nil))
            if results, a.votes > 0 {
                let tint = a.mine || (p.closed && a.votes == best) ? NSColor.controlAccentColor.withAlphaComponent(0.28) : Theme.strongFill
                l.shapes.append(.init(rect: CGRect(x: r.minX, y: r.minY, width: max(20, r.width * CGFloat(a.votes) / CGFloat(total)), height: 36), radius: 10, fill: tint))
            }
            var tx = r.minX + 12
            if let e = a.emoji {
                if e.id == 0 { label(e.name, CGRect(x: tx, y: r.minY + 8, width: 24, height: 20), .systemFont(ofSize: 15), Theme.text) } else { l.pictures.append(.init(url: CDN.emoji(e.id), rect: CGRect(x: tx, y: r.minY + 8, width: 20, height: 20), radius: 0, pixels: 40, fill: false)) }
                tx += 28
            }
            label(a.text, CGRect(x: tx, y: r.minY + 9, width: r.maxX - tx - (results ? 100 : 12), height: 18), Theme.font(-1, .medium), Theme.text)
            if results { label("\(a.votes)  ·  \(a.votes * 100 / total)%", CGRect(x: r.maxX - 110, y: r.minY + 10, width: 98, height: 17), Theme.font(-2), Theme.secondary, .right) }
            if !p.closed { l.targets.append(.init(rect: r, hit: .vote(a.id))) }
            y += 41
        }
        let left = p.closed ? "Poll closed" : p.expiry.map { "Ends " + Theme.ago($0) } ?? ""
        label("\(p.total) vote\(p.total == 1 ? "" : "s")  ·  \(left)", CGRect(x: x, y: y + 2, width: 260, height: 15), Theme.font(-3), Theme.secondary)
        if p.voted, !p.closed {
            let r = CGRect(x: x + width - 28 - 90, y: y + 1, width: 90, height: 17)
            label("Remove vote", r, Theme.font(-3, .medium), .controlAccentColor, .right)
            l.targets.append(.init(rect: r, hit: .clearVote))
        }
        y += 28
        x = outer
        l.shapes.insert(.init(rect: CGRect(x: x, y: top, width: width, height: y - top), radius: 14, fill: Theme.fill), at: at)
        y += 2
    }

    private mutating func components(_ list: [Component], _ m: Message) {
        for c in list {
            switch c.type {
            case 1:
                y += 4
                var bx = x
                var rowHeight: CGFloat = 32
                for b in c.children {
                    if b.type == 2 {
                        let f = Theme.font(-1, .medium)
                        let hasEmoji = b.emoji != nil
                        let w = max(44, ceil((b.label ?? "").size(f).width) + 26 + (hasEmoji ? 22 : 0) + (b.style == 5 ? 18 : 0))
                        if bx + w > right, bx > x { bx = x; y += 36 }
                        let r = CGRect(x: bx, y: y, width: w, height: 32)
                        button(b, r, m, f)
                        bx += w + 6
                    } else {
                        let r = CGRect(x: x, y: y, width: min(room, 400), height: 36)
                        rowHeight = 36
                        l.shapes.append(.init(rect: r, radius: 10, fill: Theme.fill, stroke: .separatorColor))
                        let chosen = b.options.filter(\.isDefault).map(\.label).joined(separator: ", ")
                        label(chosen.isEmpty ? b.placeholder ?? "Make a selection" : chosen, CGRect(x: r.minX + 12, y: y + 9, width: r.width - 44, height: 18), Theme.font(-1), chosen.isEmpty ? Theme.secondary : Theme.text)
                        l.symbols.append(.init(name: "chevron.up.chevron.down", rect: CGRect(x: r.maxX - 30, y: y, width: 24, height: 36), size: 11, color: Theme.secondary))
                        if !b.disabled { l.targets.append(.init(rect: r, hit: .menu(b))) }
                    }
                }
                y += rowHeight + 2
            case 9:
                let start = y
                let accessory = c.accessory
                let reserve: CGFloat = accessory?.type == 11 ? 84 : accessory.map { ceil(($0.label ?? "").size(Theme.font(-1, .medium)).width) + 50 } ?? 0
                var sub = RowBuilder(store: store, width: min(width, x + 440) - reserve, dark: dark, guild: guild, revealed: revealed)
                sub.x = x; sub.y = y
                sub.components(c.children, m)
                merge(sub)
                if let a = accessory {
                    if a.type == 11, let i = a.media.first {
                        let r = CGRect(x: sub.right + 12, y: start, width: 72, height: 72)
                        picture(i.proxyURL, r, radius: 8)
                        l.targets.append(.init(rect: r, hit: .embedImage(i)))
                        y = max(y, r.maxY + 2)
                    } else if a.type == 2 {
                        button(a, CGRect(x: sub.right + 12, y: start, width: reserve - 20, height: 32), m, Theme.font(-1, .medium))
                        y = max(y, start + 36)
                    }
                }
            case 10: blocks(Markdown.blocks(c.content ?? "", context(m, jumbo: false)), key: m.id)
            case 12:
                y += 4
                let maxW = min(room, RowBuilder.maxMedia)
                if c.media.count == 1, let i = c.media.first {
                    let r = CGRect(origin: CGPoint(x: x, y: y), size: RowBuilder.fit(i.width, i.height, maxW, 320))
                    picture(i.proxyURL, r)
                    l.targets.append(.init(rect: r, hit: .embedImage(i)))
                    y += r.height + 4
                } else {
                    let side = floor((maxW - 8) / 3)
                    for (k, i) in c.media.enumerated() {
                        let r = CGRect(x: x + CGFloat(k % 3) * (side + 4), y: y + CGFloat(k / 3) * (side + 4), width: side, height: side)
                        picture(i.proxyURL, r)
                        l.targets.append(.init(rect: r, hit: .embedImage(i)))
                    }
                    y += CGFloat((c.media.count + 2) / 3) * (side + 4)
                }
            case 13:
                y += 4
                let u = c.media.first?.url ?? ""
                file("doc", (URL(string: u)?.lastPathComponent) ?? "File", "Attachment", .link(u))
            case 14:
                l.shapes.append(.init(rect: CGRect(x: x, y: y + 7, width: min(room, 440), height: 1), radius: 0, fill: .separatorColor))
                y += 15
            case 17:
                y += 4
                let top = y, at = l.shapes.count, outer = x
                let w = min(room, 480)
                var sub = RowBuilder(store: store, width: x + w + 6, dark: dark, guild: guild, revealed: revealed)
                sub.x = x + 14; sub.y = y + 12
                sub.components(c.children, m)
                merge(sub)
                y += 10
                x = outer
                l.shapes.insert(.init(rect: CGRect(x: x, y: top, width: w, height: y - top), radius: 12, fill: Theme.fill), at: at)
                if let t = c.color.flatMap(Theme.color) { l.shapes.insert(.init(rect: CGRect(x: x + 5, y: top + 10, width: 3, height: y - top - 20), radius: 1.5, fill: t), at: at + 1) }
                y += 2
            default: components(c.children, m)
            }
        }
    }

    private mutating func button(_ b: Component, _ r: CGRect, _ m: Message, _ f: NSFont) {
        let fill: NSColor = switch b.style { case 1: .controlAccentColor; case 3: .systemGreen; case 4: .systemRed; default: Theme.strongFill }
        let solid = [1, 3, 4].contains(b.style)
        l.shapes.append(.init(rect: r, radius: 16, fill: b.disabled ? fill.withAlphaComponent(0.35) : fill))
        var tx = r.minX + 13
        if let e = b.emoji {
            if e.id == 0 { label(e.name, CGRect(x: tx, y: r.minY + 7, width: 20, height: 18), .systemFont(ofSize: 13), Theme.text) } else { l.pictures.append(.init(url: CDN.emoji(e.id), rect: CGRect(x: tx, y: r.minY + 8, width: 16, height: 16), radius: 0, pixels: 40, fill: false)) }
            tx += 22
        }
        label(b.label ?? "", CGRect(x: tx, y: r.minY + 7, width: r.maxX - tx - 8, height: 18), f, solid ? .white : b.disabled ? Theme.tertiary : Theme.text)
        if b.style == 5 { l.symbols.append(.init(name: "arrow.up.forward", rect: CGRect(x: r.maxX - 26, y: r.minY, width: 16, height: 32), size: 10, color: Theme.secondary)) }
        if !b.disabled { l.targets.append(.init(rect: r, hit: b.style == 5 ? .link(b.url ?? "") : .button(b), tip: b.url)) }
    }

    private mutating func reactions(_ m: Message) {
        y += 5
        var rx = x
        let f = Theme.font(-2, .medium)
        for r in m.reactions {
            let n = Theme.short(r.count)
            let w = 18 + 8 + ceil(n.size(f).width) + 18
            if rx + w > right { rx = x; y += 30 }
            let box = CGRect(x: rx, y: y, width: w, height: 26)
            l.shapes.append(.init(rect: box, radius: 13, fill: r.me ? NSColor.controlAccentColor.withAlphaComponent(0.2) : Theme.fill, stroke: r.me ? .controlAccentColor : nil))
            if r.emoji.id == 0 { label(r.emoji.name, CGRect(x: rx + 8, y: y + 3, width: 22, height: 20), .systemFont(ofSize: 14), Theme.text) } else {
                l.pictures.append(.init(url: CDN.emoji(r.emoji.id, animated: r.emoji.animated), rect: CGRect(x: rx + 9, y: y + 4, width: 18, height: 18), radius: 0, pixels: 40, animated: r.emoji.animated, fill: false))
            }
            label(n, CGRect(x: rx + 32, y: y + 5, width: w - 38, height: 16), f, r.me ? .controlAccentColor : Theme.secondary)
            l.targets.append(.init(rect: box, hit: .reaction(r.emoji), tip: r.emoji.id == 0 ? nil : ":\(r.emoji.name):"))
            rx += w + 5
        }
        if rx + 34 > right { rx = x; y += 30 }
        let add = CGRect(x: rx, y: y, width: 34, height: 26)
        l.shapes.append(.init(rect: add, radius: 13, fill: Theme.fill))
        l.symbols.append(.init(name: "face.smiling", rect: add, size: 12, color: Theme.secondary))
        l.targets.append(.init(rect: add, hit: .addReaction, tip: "Add reaction"))
        y += 28
    }

    // MARK: System messages

    static func systemText(_ m: Message, _ store: Store) -> (String, String) {
        let g = store.channels[m.channelID]?.guildID ?? 0
        let who = store.name(m.author, in: g)
        let other = m.extras?.mentions.first.flatMap { store.user($0) }.map { store.name($0, in: g) } ?? "someone"
        let place = store.channels[m.channelID]?.type.isThread ?? false ? "thread" : "group"
        let c = m.content
        switch m.type {
        case 1: return ("person.badge.plus", m.extras?.mentions.first == m.author.id ? "\(who) joined the \(place)" : "\(who) added \(other) to the \(place)")
        case 2: return ("person.badge.minus", m.extras?.mentions.first == m.author.id ? "\(who) left the \(place)" : "\(who) removed \(other) from the \(place)")
        case 3:
            if let e = m.extras?.callEnded { return ("phone.down", "Call from \(who) · \(Theme.duration(max(0, e.timeIntervalSince(m.date))))") }
            return ("phone", "\(who) started a call")
        case 4: return ("pencil", c.isEmpty ? "\(who) removed the name" : "\(who) renamed this to \(c)")
        case 5: return ("photo", "\(who) changed the icon")
        case 6: return ("pin", "\(who) pinned a message")
        case 7: return ("arrow.right", "\(who) joined the server")
        case 8: return ("sparkles", "\(who) boosted the server\(c.isEmpty ? "" : " \(c) times")")
        case 9, 10, 11: return ("sparkles", "\(who) boosted the server to level \(m.type - 8)")
        case 12: return ("dot.radiowaves.left.and.right", "\(who) set up updates from \(c) in this channel")
        case 14...17: return ("safari", "This server's Discovery status changed")
        case 18: return ("bubble.left.and.bubble.right", "\(who) started a thread: \(c)")
        case 22: return ("person.badge.plus", "Invite some people to get this server going")
        case 24: return ("shield", "AutoMod acted on a message from \(who)")
        case 25: return ("star", "\(who) subscribed to a role")
        case 27: return ("dot.radiowaves.left.and.right", "\(who) started the stage: \(c)")
        case 28: return ("dot.radiowaves.left.and.right", "\(who) ended the stage: \(c)")
        case 29: return ("mic", "\(who) is now speaking")
        case 30: return ("hand.raised", "\(who) asked to speak")
        case 31: return ("text.quote", "\(who) changed the stage topic to \(c)")
        case 36, 37: return ("shield", "\(who) changed the server's safety settings")
        case 38, 39: return ("shield", "\(who) filed a raid report")
        case 44: return ("bag", "\(who) bought something from the server shop")
        case 65: return ("waveform", "\(who) started a voice hangout")
        case 67: return ("person.crop.circle.badge.checkmark", "\(who) accepted your friend request")
        default: return ("info.circle", c.isEmpty ? "\(who) did something this version of Macord doesn't know about" : c)
        }
    }

    private mutating func system(_ m: Message) {
        let (icon, s) = RowBuilder.systemText(m, store)
        let who = store.name(m.author, in: guild?.id ?? 0)
        let a = NSMutableAttributedString(string: s, attributes: [.font: Theme.font(-0.5), .foregroundColor: Theme.secondary])
        if s.hasPrefix(who) { a.addAttributes([.font: Theme.font(-0.5, .semibold), .foregroundColor: Theme.text, .action: TextAction(.user(m.author.id))], range: NSRange(location: 0, length: who.utf16.count)) }
        a.append(NSAttributedString(string: "   " + Theme.stamp(m.date), attributes: [.font: Theme.font(-3), .foregroundColor: Theme.tertiary]))
        l.symbols.append(.init(name: icon, rect: CGRect(x: 16, y: y, width: RowBuilder.avatar, height: 18), size: 12, color: Theme.secondary))
        let b = TextBlock(a, width: room)
        l.texts.append(.init(block: b, origin: CGPoint(x: x, y: y)))
        y += b.size.height + 3
        if m.type == 6, m.referenceID != 0 { l.targets.append(.init(rect: CGRect(x: x + 60, y: y - 22, width: room - 60, height: 22), hit: .jump(guild: guild?.id ?? 0, channel: m.channelID, message: m.referenceID))) }
        if m.type == 18, m.referenceChannel != 0 { l.targets.append(.init(rect: CGRect(x: x + 60, y: y - 22, width: room - 60, height: 22), hit: .thread(m.referenceChannel))) }
        if m.type == 3, m.extras?.callEnded == nil {
            let r = CGRect(x: x, y: y + 2, width: 60, height: 26)
            l.shapes.append(.init(rect: r, radius: 13, fill: .systemGreen))
            label("Join", CGRect(x: r.minX, y: r.minY + 5, width: 60, height: 16), Theme.font(-1.5, .semibold), .white, .center)
            l.targets.append(.init(rect: r, hit: .joinCall))
            y += 32
        }
        if !m.embeds.isEmpty, m.type == 24 { embeds(m) }
        if !m.reactions.isEmpty { reactions(m) }
    }
}
