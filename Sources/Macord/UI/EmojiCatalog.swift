import Foundation

/// The Unicode emoji, with names. Built from the system's own Unicode data the first time it's needed
/// and thrown away again with the picker, instead of shipping a JSON table.
enum EmojiCatalog {
    struct Item { var emoji: String; var name: String }

    /// Short names people type that differ from the Unicode ones.
    static let aliases: [String: String] = [
        "smile": "😄", "smiley": "😃", "grin": "😁", "joy": "😂", "rofl": "🤣", "laughing": "😆", "sweat_smile": "😅", "wink": "😉", "blush": "😊", "heart_eyes": "😍", "kissing_heart": "😘", "thinking": "🤔",
        "neutral_face": "😐", "expressionless": "😑", "unamused": "😒", "rolling_eyes": "🙄", "smirk": "😏", "sob": "😭", "cry": "😢", "angry": "😠", "rage": "😡", "scream": "😱", "flushed": "😳", "sleeping": "😴",
        "sunglasses": "😎", "nerd": "🤓", "skull": "💀", "clown": "🤡", "ghost": "👻", "robot": "🤖", "poop": "💩", "pleading_face": "🥺", "pensive": "😔", "weary": "😩", "tired_face": "😫", "upside_down": "🙃",
        "slight_smile": "🙂", "melting_face": "🫠", "saluting_face": "🫡", "moyai": "🗿", "thumbsup": "👍", "+1": "👍", "thumbsdown": "👎", "-1": "👎", "ok_hand": "👌", "clap": "👏", "pray": "🙏", "wave": "👋", "muscle": "💪",
        "raised_hands": "🙌", "point_up": "☝️", "point_right": "👉", "point_left": "👈", "point_down": "👇", "v": "✌️", "fingers_crossed": "🤞", "handshake": "🤝", "eyes": "👀", "brain": "🧠", "heart": "❤️", "orange_heart": "🧡",
        "yellow_heart": "💛", "green_heart": "💚", "blue_heart": "💙", "purple_heart": "💜", "black_heart": "🖤", "white_heart": "🤍", "broken_heart": "💔", "fire": "🔥", "sparkles": "✨", "star": "⭐️", "100": "💯", "boom": "💥",
        "tada": "🎉", "confetti_ball": "🎊", "gift": "🎁", "rocket": "🚀", "white_check_mark": "✅", "x": "❌", "warning": "⚠️", "question": "❓", "exclamation": "❗️", "bulb": "💡", "lock": "🔒", "key": "🔑", "bug": "🐛", "computer": "💻",
        "coffee": "☕️", "beer": "🍺", "pizza": "🍕", "cake": "🍰", "dog": "🐶", "cat": "🐱", "sun": "☀️", "rainbow": "🌈", "snowflake": "❄️", "zap": "⚡️", "moneybag": "💰", "trophy": "🏆", "soccer": "⚽️", "video_game": "🎮", "headphones": "🎧",
        "shrug": "🤷", "facepalm": "🤦", "wastebasket": "🗑️", "pushpin": "📌", "calendar": "📅", "memo": "📝", "books": "📚", "arrow_up": "⬆️", "arrow_down": "⬇️", "heart_hands": "🫶",
    ]

    private static let ranges: [(String, String, [ClosedRange<UInt32>])] = [
        ("Smileys & People", "face.smiling", [0x1F600...0x1F64F, 0x1F910...0x1F92F, 0x1F970...0x1F97A, 0x1FAE0...0x1FAE9, 0x1F47B...0x1F480, 0x1F440...0x1F47A, 0x1F481...0x1F487, 0x1F930...0x1F93A, 0x1F9B0...0x1F9BF, 0x1F9CD...0x1F9DF, 0x1FAF0...0x1FAF8, 0x270A...0x270D, 0x1F48B...0x1F48F]),
        ("Nature", "leaf", [0x1F400...0x1F43F, 0x1F980...0x1F9AE, 0x1FAB0...0x1FABD, 0x1F330...0x1F344, 0x1F30D...0x1F320, 0x1F300...0x1F30C, 0x2600...0x2604, 0x26C4...0x26C5, 0x2744...0x2744, 0x2B50...0x2B50]),
        ("Food", "fork.knife", [0x1F345...0x1F37F, 0x1F950...0x1F96F, 0x1F9C0...0x1F9CB, 0x1FAD0...0x1FADB, 0x2615...0x2615]),
        ("Activity", "figure.run", [0x1F380...0x1F3CF, 0x1F93C...0x1F94F, 0x26BD...0x26BE, 0x1F9E9...0x1F9E9, 0x1FA70...0x1FA7C]),
        ("Places", "car", [0x1F3D0...0x1F3F0, 0x1F680...0x1F6FC, 0x26EA...0x26FD, 0x2693...0x2693, 0x2708...0x2708]),
        ("Objects", "lightbulb", [0x1F488...0x1F53D, 0x1F54B...0x1F567, 0x1F570...0x1F5FF, 0x1F9E0...0x1F9FF, 0x1FA80...0x1FAAF, 0x231A...0x23FA]),
        ("Symbols", "heart", [0x2764...0x2764, 0x1F9E1...0x1F9E1, 0x1F493...0x1F49F, 0x2705...0x2705, 0x274C...0x2757, 0x2795...0x27BF, 0x26A0...0x26AB, 0x2934...0x2B55, 0x1F191...0x1F19A, 0x1F7E0...0x1F7F0]),
    ]

    static func sections() -> [(name: String, symbol: String, items: [Item])] {
        var byEmoji: [String: String] = [:]
        for (k, v) in aliases where byEmoji[v] == nil || k.count > byEmoji[v]!.count { byEmoji[v] = k }
        var seen = Set<String>()
        var out = ranges.map { name, symbol, list in
            var items: [Item] = []
            for r in list {
                for v in r {
                    guard let u = Unicode.Scalar(v), u.properties.isEmoji, v > 0xFF, !(0x1F3FB...0x1F3FF).contains(v), !(0x1F1E6...0x1F1FF).contains(v), let n = u.properties.name else { continue }
                    let s = u.properties.isEmojiPresentation ? String(u) : String(u) + "\u{FE0F}"
                    guard seen.insert(s).inserted else { continue }
                    items.append(Item(emoji: s, name: byEmoji[s] ?? byEmoji[s + "\u{FE0F}"] ?? n.lowercased().replacingOccurrences(of: " ", with: "_")))
                }
            }
            return (name: name, symbol: symbol, items: items)
        }
        let flags = Locale.Region.isoRegions.filter { $0.identifier.count == 2 && $0.identifier.allSatisfy(\.isLetter) }.compactMap { r -> Item? in
            let s = String(String.UnicodeScalarView(r.identifier.unicodeScalars.compactMap { Unicode.Scalar(0x1F1E6 + $0.value - 65) }))
            guard let n = Locale.current.localizedString(forRegionCode: r.identifier) else { return nil }
            return Item(emoji: s, name: "flag_" + n.lowercased().replacingOccurrences(of: " ", with: "_"))
        }
        out.append((name: "Flags", symbol: "flag", items: flags))
        return out
    }

    static func search(_ q: String, limit: Int = 8) -> [Item] {
        let q = q.lowercased()
        var out = aliases.filter { $0.key.hasPrefix(q) }.sorted { $0.key.count < $1.key.count }.map { Item(emoji: $0.value, name: $0.key) }
        guard out.count < limit, q.count > 1 else { return Array(out.prefix(limit)) }
        let known = Set(out.map(\.emoji))
        out += sections().flatMap(\.items).filter { $0.name.contains(q) && !known.contains($0.emoji) }.sorted { $0.name.count < $1.name.count }
        return Array(out.prefix(limit))
    }
}
