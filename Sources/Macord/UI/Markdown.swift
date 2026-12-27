import AppKit

/// What happens when a piece of text is clicked.
final class TextAction: NSObject {
    enum Kind {
        case link(String), user(Snowflake), role(Snowflake), channel(Snowflake)
        case message(guild: Snowflake, channel: Snowflake, message: Snowflake)
        case spoiler(Int), timestamp(Date)
    }
    let kind: Kind
    init(_ k: Kind) { kind = k }

    var tooltip: String? {
        switch kind {
        case .link(let s): s
        case .timestamp(let d): Theme.fullDate(d)
        case .spoiler: "Show spoiler"
        default: nil
        }
    }

    /// Links into Discord open in the app.
    static func link(_ s: String) -> TextAction {
        if let r = s.range(of: "/channels/"), s[..<r.lowerBound].hasSuffix("discord.com") || s[..<r.lowerBound].hasSuffix("discordapp.com") {
            let p = s[r.upperBound...].split(whereSeparator: { "/?#".contains($0) }).map(String.init)
            let guild = p.first.flatMap(UInt64.init) ?? 0
            if p.count >= 3, let c = UInt64(p[1]), let m = UInt64(p[2]) { return TextAction(.message(guild: guild, channel: c, message: m)) }
            if p.count == 2, let c = UInt64(p[1]) { return TextAction(.channel(c)) }
        }
        return TextAction(.link(s))
    }
}

final class EmojiBox: NSObject {
    let emoji: Emoji
    let size: CGFloat
    init(_ e: Emoji, _ s: CGFloat) { emoji = e; size = s }

    /// A one-character placeholder the emoji picture is laid over.
    static func string(_ e: Emoji, _ size: CGFloat, _ base: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let box = EmojiBox(e, size)
        var callbacks = CTRunDelegateCallbacks(version: kCTRunDelegateCurrentVersion, dealloc: { Unmanaged<EmojiBox>.fromOpaque($0).release() },
            getAscent: { Unmanaged<EmojiBox>.fromOpaque($0).takeUnretainedValue().size * 0.78 },
            getDescent: { Unmanaged<EmojiBox>.fromOpaque($0).takeUnretainedValue().size * 0.22 },
            getWidth: { Unmanaged<EmojiBox>.fromOpaque($0).takeUnretainedValue().size + 1 })
        var a = base
        a[.emoji] = box
        a[.markup] = e.id == 0 ? e.name : ":\(e.name):"
        a[kCTRunDelegateAttributeName as NSAttributedString.Key] = CTRunDelegateCreate(&callbacks, Unmanaged.passRetained(box).toOpaque())
        return NSAttributedString(string: "\u{FFFC}", attributes: a)
    }
}

enum Block {
    case text(NSAttributedString)
    case code(String, language: String)
    case quote([Block])
}

/// Discord-flavoured Markdown.
struct Markdown {
    struct Context {
        var store: Store
        var guild: Snowflake = 0
        var size: CGFloat = 0          // delta from the body font
        var color: NSColor = Theme.text
        var links = true               // embeds and bot text allow [masked](links)
        var jumbo = true
        var revealed: Set<Int> = []
    }

    private var ctx: Context
    private var spoilers = 0

    static func blocks(_ s: String, _ ctx: Context) -> [Block] {
        var m = Markdown(ctx: ctx)
        if ctx.jumbo, let big = m.jumbo(s) { return [.text(big)] }
        return m.parse(s).map(drawn)
    }

    static func inline(_ s: String, _ ctx: Context) -> NSAttributedString {
        var m = Markdown(ctx: ctx)
        return drawn(m.inline(Array(s), m.base))
    }

    private static func drawn(_ b: Block) -> Block {
        switch b { case .text(let a): .text(drawn(a)); case .quote(let l): .quote(l.map(drawn)); case .code: b }
    }

    /// Unicode emoji become pictures too, unless Apple's are preferred.
    private static func drawn(_ a: NSAttributedString) -> NSAttributedString {
        guard Twemoji.isIn(a.string) else { return a }
        let out = NSMutableAttributedString(attributedString: a)
        var at = 0
        for c in a.string {
            let n = c.utf16.count
            if c.isEmoji {
                let attrs = out.attributes(at: at, effectiveRange: nil)
                out.replaceCharacters(in: NSRange(location: at, length: n), with: EmojiBox.string(Emoji(id: 0, name: String(c)), ((attrs[.font] as? NSFont)?.pointSize ?? Theme.fontSize) * 1.45, attrs))
                at += 1
            } else { at += n }
        }
        return out
    }

    /// Plain text for notifications, reply previews and the like.
    static func plain(_ s: String, _ store: Store, guild: Snowflake) -> String {
        var c = Context(store: store, guild: guild)
        c.jumbo = false
        let a = inline(s.replacingOccurrences(of: "```", with: ""), c)
        var out = ""
        a.enumerateAttributes(in: NSRange(location: 0, length: a.length)) { attrs, r, _ in
            if attrs[.spoiler] != nil { out += "▒▒▒▒" } else if attrs[.emoji] != nil { out += attrs[.markup] as? String ?? "" } else { out += (a.string as NSString).substring(with: r) }
        }
        return out.split(whereSeparator: \.isNewline).joined(separator: " ")
    }

    private init(ctx: Context) { self.ctx = ctx }

    private var base: [NSAttributedString.Key: Any] { [.font: Theme.font(ctx.size), .foregroundColor: ctx.color] }

    // MARK: Blocks

    private mutating func parse(_ s: String) -> [Block] {
        var out: [Block] = []
        var rest = s[...]
        while let open = rest.range(of: "```") {
            guard let close = rest[open.upperBound...].range(of: "```"), close.lowerBound > open.upperBound else { break }
            var before = rest[..<open.lowerBound]
            if before.hasSuffix("\n") { before = before.dropLast() }
            if !before.isEmpty { out += lines(String(before)) }
            var code = rest[open.upperBound..<close.lowerBound]
            var language = ""
            if let nl = code.firstIndex(of: "\n") {
                let first = code[..<nl]
                if !first.isEmpty, first.allSatisfy({ $0.isLetter || $0.isNumber || "+-#_.".contains($0) }) { language = first.lowercased(); code = code[code.index(after: nl)...] }
            }
            while code.hasPrefix("\n") { code = code.dropFirst() }
            while let l = code.last, l.isWhitespace { code = code.dropLast() }
            out.append(.code(String(code), language: language))
            rest = rest[close.upperBound...]
            if rest.hasPrefix("\n") { rest = rest.dropFirst() }
        }
        if !rest.isEmpty { out += lines(String(rest)) }
        return out
    }

    private mutating func lines(_ s: String) -> [Block] {
        var out: [Block] = []
        var pending = NSMutableAttributedString()
        func flush() {
            guard pending.length > 0 else { return }
            if pending.string.hasSuffix("\n") { pending.deleteCharacters(in: NSRange(location: pending.length - 1, length: 1)) }
            out.append(.text(pending))
            pending = NSMutableAttributedString()
        }
        let all = s.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var paragraph: [String] = []
        // Spans can cross lines, so ordinary lines are parsed together.
        func endParagraph(_ m: inout Markdown) {
            guard !paragraph.isEmpty else { return }
            pending.append(m.inline(Array(paragraph.joined(separator: "\n")), m.base))
            pending.append(NSAttributedString(string: "\n", attributes: m.base))
            paragraph = []
        }
        var i = 0
        while i < all.count {
            let l = all[i]
            if l.hasPrefix(">>> ") {
                endParagraph(&self); flush()
                let body = ([String(l.dropFirst(4))] + all[(i + 1)...]).joined(separator: "\n")
                out.append(.quote(parse(body)))
                return out
            }
            if l.hasPrefix("> ") || l == ">" {
                endParagraph(&self); flush()
                var q: [String] = []
                while i < all.count, all[i].hasPrefix("> ") || all[i] == ">" { q.append(String(all[i].dropFirst(2))); i += 1 }
                out.append(.quote(lines(q.joined(separator: "\n"))))
                continue
            }
            if let (size, text) = Markdown.heading(l) {
                endParagraph(&self)
                let p = NSMutableParagraphStyle()
                p.paragraphSpacingBefore = pending.length == 0 ? 0 : 6
                p.paragraphSpacing = 2
                var a = base
                a[.font] = Theme.font(size, .bold)
                a[.paragraphStyle] = p
                pending.append(inline(Array(text), a))
                pending.append(NSAttributedString(string: "\n", attributes: a))
            } else if l.hasPrefix("-# ") {
                endParagraph(&self)
                var a = base
                a[.font] = Theme.font(-2.5)
                a[.foregroundColor] = Theme.secondary
                pending.append(inline(Array(l.dropFirst(3)), a))
                pending.append(NSAttributedString(string: "\n", attributes: a))
            } else if let (indent, bullet, text) = Markdown.item(l) {
                endParagraph(&self)
                let p = NSMutableParagraphStyle()
                let x = CGFloat(indent) * 18 + 4
                p.firstLineHeadIndent = x
                p.headIndent = x + 18
                p.tabStops = [NSTextTab(textAlignment: .left, location: x + 18)]
                p.defaultTabInterval = 18
                var a = base
                a[.paragraphStyle] = p
                pending.append(NSAttributedString(string: bullet + "\t", attributes: a))
                pending.append(inline(Array(text), a))
                pending.append(NSAttributedString(string: "\n", attributes: a))
            } else {
                paragraph.append(l)
            }
            i += 1
        }
        endParagraph(&self)
        flush()
        return out
    }

    private static func heading(_ l: String) -> (CGFloat, Substring)? {
        for (mark, size) in [("# ", CGFloat(8)), ("## ", 5.0), ("### ", 2.0)] where l.hasPrefix(mark) {
            let t = l.dropFirst(mark.count)
            return t.allSatisfy(\.isWhitespace) ? nil : (size, t)
        }
        return nil
    }

    private static func item(_ l: String) -> (Int, String, Substring)? {
        let spaces = l.prefix { $0 == " " }.count
        let t = l.dropFirst(spaces)
        if t.hasPrefix("- ") || t.hasPrefix("* ") { return (min(spaces / 2, 6), spaces >= 2 ? "◦" : "•", t.dropFirst(2)) }
        let digits = t.prefix { $0.isASCII && $0.isNumber }
        if !digits.isEmpty, digits.count < 5, t.dropFirst(digits.count).hasPrefix(". ") { return (min(spaces / 2, 6), digits + ".", t.dropFirst(digits.count + 2)) }
        return nil
    }

    // MARK: Inline

    private mutating func inline(_ c: [Character], _ attrs: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let out = NSMutableAttributedString()
        var plain = ""
        func flush() {
            if !plain.isEmpty { out.append(NSAttributedString(string: plain, attributes: attrs)); plain = "" }
        }
        func find(_ mark: String, from: Int) -> Int? {
            let m = Array(mark)
            var k = from
            while k + m.count <= c.count {
                if c[k] == "\\" { k += 2; continue }
                if c[k] == m[0], Array(c[k..<k + m.count]) == m { return k }
                k += 1
            }
            return nil
        }
        func starts(_ s: String, _ at: Int) -> Bool {
            var k = at
            for ch in s { guard k < c.count, c[k] == ch else { return false }; k += 1 }
            return true
        }
        var i = 0
        while i < c.count {
            let ch = c[i]
            switch ch {
            case "\\":
                if i + 1 < c.count, c[i + 1].isASCII, c[i + 1].isPunctuation || c[i + 1].isSymbol { plain.append(c[i + 1]); i += 2; continue }
            case "`":
                let ticks = starts("``", i) ? 2 : 1
                if let e = find(String(repeating: "`", count: ticks), from: i + ticks), e > i + ticks {
                    flush()
                    var a = attrs
                    let size = (attrs[.font] as? NSFont)?.pointSize ?? Theme.fontSize
                    a[.font] = NSFont.monospacedSystemFont(ofSize: size - 1, weight: .regular)
                    a[.pill] = Theme.strongFill
                    out.append(NSAttributedString(string: "\u{2009}" + String(c[(i + ticks)..<e]).trimmingCharacters(in: ticks == 2 ? .whitespaces : []) + "\u{2009}", attributes: a))
                    i = e + ticks
                    continue
                }
            case "*", "_", "~", "|":
                var matched = false
                for (mark, kind) in [("***", 0), ("**", 1), ("__", 2), ("~~", 3), ("||", 4), ("*", 5), ("_", 5)] where starts(mark, i) {
                    let n = mark.count
                    guard var e = find(mark, from: i + n), e > i + n else { continue }
                    if mark == "*" {
                        if c[i + 1].isWhitespace || c[e - 1].isWhitespace { continue }
                        // Don't let a lone * grab half of a **.
                        while e + 1 < c.count, c[e + 1] == "*", let next = find("*", from: e + 2) { e = next }
                    }
                    // An underscore inside a word is just an underscore.
                    if mark == "_", (i > 0 && c[i - 1].isLetter) || (e + 1 < c.count && (c[e + 1].isLetter || c[e + 1].isNumber)) { continue }
                    flush()
                    var a = attrs
                    let f = attrs[.font] as? NSFont ?? Theme.font()
                    switch kind {
                    case 0: a[.font] = f.adding([.bold, .italic])
                    case 1: a[.font] = f.adding(.bold)
                    case 2: a[.underlineStyle] = NSUnderlineStyle.single.rawValue
                    case 3: a[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                    case 4:
                        spoilers += 1
                        if ctx.revealed.contains(spoilers) { a[.pill] = Theme.fill } else { a[.spoiler] = spoilers; a[.action] = TextAction(.spoiler(spoilers)) }
                    default: a[.font] = f.adding(.italic)
                    }
                    out.append(inline(Array(c[(i + n)..<e]), a))
                    i = e + n
                    matched = true
                    break
                }
                if matched { continue }
            case "<":
                if let e = c[i...].firstIndex(of: ">"), e - i < 400, let s = token(String(c[(i + 1)..<e]), attrs) {
                    flush()
                    out.append(s)
                    i = e + 1
                    continue
                }
            case "[":
                if ctx.links, let m = find("](", from: i + 1), let e = find(")", from: m + 2) {
                    var url = String(c[(m + 2)..<e]).trimmingCharacters(in: .whitespaces)
                    if let q = url.firstIndex(of: " ") { url = String(url[..<q]) }
                    if url.hasPrefix("<"), url.hasSuffix(">") { url = String(url.dropFirst().dropLast()) }
                    if url.hasPrefix("http://") || url.hasPrefix("https://") {
                        flush()
                        var a = attrs
                        a[.foregroundColor] = NSColor.linkColor
                        a[.action] = TextAction.link(url)
                        out.append(inline(Array(c[(i + 1)..<m]), a))
                        i = e + 1
                        continue
                    }
                }
            case "h":
                if attrs[.action] == nil, starts("http://", i) || starts("https://", i) {
                    var e = i
                    while e < c.count, !c[e].isWhitespace, c[e] != "<", c[e] != ">" { e += 1 }
                    while e > i, ".,:;\"'!?*|".contains(c[e - 1]) || (c[e - 1] == ")" && !c[i..<e].contains("(")) { e -= 1 }
                    let url = String(c[i..<e])
                    if url.count > 10 {
                        flush()
                        var a = attrs
                        a[.foregroundColor] = NSColor.linkColor
                        a[.action] = TextAction.link(url)
                        out.append(NSAttributedString(string: url, attributes: a))
                        i = e
                        continue
                    }
                }
            case "@":
                if starts("@everyone", i) || starts("@here", i) {
                    let w = starts("@here", i) ? "@here" : "@everyone"
                    flush()
                    out.append(pill(w, nil, attrs))
                    i += w.count
                    continue
                }
            default: break
            }
            plain.append(ch)
            i += 1
        }
        flush()
        return out
    }

    private func pill(_ s: String, _ action: TextAction?, _ attrs: [NSAttributedString.Key: Any], _ color: NSColor? = nil) -> NSAttributedString {
        var a = attrs
        a[.font] = (attrs[.font] as? NSFont ?? Theme.font()).adding(.bold, weight: .medium)
        a[.foregroundColor] = color ?? NSColor.controlAccentColor
        a[.pill] = (color ?? NSColor.controlAccentColor).withAlphaComponent(0.14)
        a[.action] = action
        return NSAttributedString(string: s, attributes: a)
    }

    /// Mentions, custom emoji, timestamps and <links>.
    private func token(_ t: String, _ attrs: [NSAttributedString.Key: Any]) -> NSAttributedString? {
        if t.hasPrefix("@&"), let id = UInt64(t.dropFirst(2)) {
            let r = ctx.store.guilds[ctx.guild]?.role(id)
            return pill("@" + (r?.name ?? "deleted role"), TextAction(.role(id)), attrs, r.flatMap { Theme.color($0.color) })
        }
        if t.hasPrefix("@"), let id = UInt64(t.dropFirst(t.hasPrefix("@!") ? 2 : 1)) {
            let name = ctx.store.user(id).map { ctx.store.name($0, in: ctx.guild) } ?? "unknown user"
            return pill("@" + name, TextAction(.user(id)), attrs)
        }
        if t.hasPrefix("#"), let id = UInt64(t.dropFirst()) {
            guard let c = ctx.store.channels[id], ctx.store.isVisible(c) else { return pill("# No access", nil, attrs) }
            return pill((c.type.isVoice ? "♪ " : "#") + ctx.store.title(c), TextAction(.channel(id)), attrs)
        }
        if t.hasPrefix("id:") { return pill(t.dropFirst(3).capitalized, nil, attrs) }
        if t.hasPrefix("/"), let c = t.lastIndex(of: ":") { return pill(String(t[..<c]), nil, attrs) }
        let animated = t.hasPrefix("a:")
        if animated || t.hasPrefix(":") {
            let p = t.split(separator: ":")
            if let id = p.last.flatMap({ UInt64($0) }), p.count == (animated ? 3 : 2) {
                let size = ((attrs[.font] as? NSFont)?.pointSize ?? Theme.fontSize) * 1.45
                return EmojiBox.string(Emoji(id: id, name: String(p[p.count - 2]), animated: animated), size, attrs)
            }
        }
        if t.hasPrefix("t:") {
            let p = t.split(separator: ":")
            guard p.count >= 2, let s = Double(p[1]) else { return nil }
            let d = Date(timeIntervalSince1970: s)
            var a = attrs
            a[.pill] = Theme.fill
            a[.action] = TextAction(.timestamp(d))
            let style: String = p.count > 2 ? String(p[2]) : "f"
            let text: String
            switch style {
            case "R": text = Theme.ago(d)
            case "t", "T": text = Theme.time(d)
            case "d": text = d.formatted(date: .numeric, time: .omitted)
            case "D": text = d.formatted(date: .long, time: .omitted)
            case "F": text = Theme.fullDate(d)
            default: text = d.formatted(date: .long, time: .shortened)
            }
            return NSAttributedString(string: text, attributes: a)
        }
        if t.hasPrefix("https://") || t.hasPrefix("http://"), !t.contains(" ") {
            var a = attrs
            a[.foregroundColor] = NSColor.linkColor
            a[.action] = TextAction.link(t)
            return NSAttributedString(string: t, attributes: a)
        }
        return nil
    }

    /// Messages that are nothing but emoji are shown large.
    private func jumbo(_ s: String) -> NSAttributedString? {
        guard s.utf8.count < 1500 else { return nil }
        let out = NSMutableAttributedString()
        var a = base
        a[.font] = NSFont.systemFont(ofSize: 40)
        var n = 0
        var i = s.startIndex
        while i < s.endIndex {
            let c = s[i]
            if c.isWhitespace { out.append(NSAttributedString(string: String(c), attributes: a)); i = s.index(after: i); continue }
            if c == "<", let e = s[i...].firstIndex(of: ">") {
                let p = s[s.index(after: i)..<e].split(separator: ":", omittingEmptySubsequences: false)
                guard p.count == 3, p[0].isEmpty || p[0] == "a", let id = UInt64(p[2]) else { return nil }
                out.append(EmojiBox.string(Emoji(id: id, name: String(p[1]), animated: p[0] == "a"), 46, a))
                i = s.index(after: e)
            } else if c.isEmoji { out.append(Twemoji.enabled ? EmojiBox.string(Emoji(id: 0, name: String(c)), 46, a) : NSAttributedString(string: String(c), attributes: a)); i = s.index(after: i) } else { return nil }
            n += 1
            if n > 27 { return nil }
        }
        return n > 0 ? out : nil
    }
}

extension Character {
    var isEmoji: Bool {
        guard let f = unicodeScalars.first else { return false }
        return f.properties.isEmojiPresentation || (f.properties.isEmoji && unicodeScalars.count > 1 && !(f.value < 0x80 && unicodeScalars.count == 1))
    }
}

extension NSFont {
    func adding(_ traits: NSFontDescriptor.SymbolicTraits, weight: NSFont.Weight? = nil) -> NSFont {
        if let weight, !fontDescriptor.symbolicTraits.contains(.bold) { return .systemFont(ofSize: pointSize, weight: weight) }
        return NSFont(descriptor: fontDescriptor.withSymbolicTraits(fontDescriptor.symbolicTraits.union(traits)), size: pointSize) ?? self
    }
}

/// A small highlighter that knows the shape of most languages: strings, comments, numbers and keywords.
enum Highlighter {
    private static let keywords: Set<String> = [
        "func", "function", "fn", "def", "let", "var", "const", "class", "struct", "enum", "protocol", "interface", "trait", "impl", "extension", "import", "from", "export", "package",
        "use", "using", "namespace", "module", "return", "if", "else", "elif", "for", "while", "do", "switch", "case", "default", "break", "continue", "in", "of", "is", "as", "guard", "where", "match",
        "try", "catch", "except", "finally", "throw", "throws", "raise", "async", "await", "yield", "new", "delete", "public", "private", "protected", "internal", "static", "final", "override", "self", "this",
        "super", "nil", "null", "None", "true", "false", "True", "False", "undefined", "void", "int", "float", "double", "bool", "string", "char", "long", "unsigned", "auto", "pub", "mut", "ref", "type",
        "typedef", "extern", "lambda", "with", "pass", "and", "or", "not", "select", "SELECT", "FROM", "WHERE", "INSERT", "UPDATE", "DELETE", "JOIN", "ON", "GROUP", "BY", "ORDER", "echo", "then", "fi", "done", "end", "local",
    ]

    static func highlight(_ s: String, language: String) -> NSAttributedString {
        let out = NSMutableAttributedString(string: s, attributes: [.font: Theme.mono(), .foregroundColor: Theme.text])
        guard !language.isEmpty, !["txt", "text", "ansi", "md"].contains(language) else { return out }
        let c = Array(s.utf16)
        func color(_ a: Int, _ b: Int, _ k: NSColor) { out.addAttribute(.foregroundColor, value: k, range: NSRange(location: a, length: b - a)) }
        if language == "diff" {
            var at = 0
            for l in s.split(separator: "\n", omittingEmptySubsequences: false) {
                let n = l.utf16.count
                if l.hasPrefix("+") { color(at, at + n, .systemGreen) } else if l.hasPrefix("-") { color(at, at + n, .systemRed) }
                at += n + 1
            }
            return out
        }
        let hash = ["py", "python", "sh", "bash", "zsh", "yaml", "yml", "toml", "rb", "ruby", "r", "makefile", "dockerfile", "nix"].contains(language)
        func isWord(_ u: UInt16) -> Bool { (u >= 48 && u <= 57) || (u >= 65 && u <= 90) || (u >= 97 && u <= 122) || u == 95 }
        var i = 0
        while i < c.count {
            let u = c[i]
            if u == 34 || u == 39 || u == 96 {
                var e = i + 1
                while e < c.count, c[e] != u, c[e] != 10 || u == 96 { e += c[e] == 92 ? 2 : 1 }
                e = min(e + 1, c.count)
                color(i, e, .systemRed)
                i = e
            } else if (u == 47 && i + 1 < c.count && c[i + 1] == 47) || (hash && u == 35) || (language.hasPrefix("lua") || language == "sql") && u == 45 && i + 1 < c.count && c[i + 1] == 45 {
                var e = i
                while e < c.count, c[e] != 10 { e += 1 }
                color(i, e, .systemGray)
                i = e
            } else if u == 47, i + 1 < c.count, c[i + 1] == 42 {
                var e = i + 2
                while e + 1 < c.count, !(c[e] == 42 && c[e + 1] == 47) { e += 1 }
                e = min(e + 2, c.count)
                color(i, e, .systemGray)
                i = e
            } else if isWord(u) {
                var e = i
                while e < c.count, isWord(c[e]) { e += 1 }
                let w = String(decoding: c[i..<e], as: UTF16.self)
                if u >= 48, u <= 57 { color(i, e, .systemBlue) } else if keywords.contains(w) { color(i, e, .systemPink) } else if u >= 65, u <= 90 { color(i, e, .systemTeal) } else if e < c.count, c[e] == 40 { color(i, e, .systemPurple) }
                i = e
            } else { i += 1 }
        }
        return out
    }
}
