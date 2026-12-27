import AppKit

/// Slash commands. Options are typed as `name: value`, with the names filled in for you.
enum Commands {
    struct Option { var name: String; var about: String; var type: Int; var required: Bool; var choices: [(name: String, value: Any)] }
    struct Command { var id: Snowflake; var application: Snowflake; var version: String; var path: [String]; var about: String; var options: [Option]; var app: String; var groupTypes: [Int]; var guild: Snowflake }

    private static var cache: (channel: Snowflake, list: [Command])?
    private static var contextual: [(id: Snowflake, application: Snowflake, version: String, name: String, type: Int, app: String, guild: Snowflake)] = []
    private static var loading: Snowflake = 0

    private static let builtIn: [(String, String, String)] = [("shrug", "Add ¯\\_(ツ)_/¯", " ¯\\_(ツ)_/¯"), ("tableflip", "Flip a table", " (╯°□°)╯︵ ┻━┻"), ("unflip", "Put the table back", " ┬─┬ノ( º _ ºノ)"), ("me", "Say it in italics", ""), ("spoiler", "Hide your message", ""), ("nick", "Change your nickname here", "")]

    static func load(_ c: Channel, _ done: @escaping () -> Void) {
        guard cache?.channel != c.id, loading != c.id else { return }
        loading = c.id
        let path = c.guildID != 0 ? "/guilds/\(c.guildID)/application-command-index" : "/channels/\(c.id)/application-command-index"
        API.shared.get(path) { r in
            guard loading == c.id else { return }
            loading = 0
            var list: [Command] = []
            contextual = []
            var apps: [Snowflake: String] = [:]
            for a in r.json["applications"] { apps[a["id"].id] = a["name"].text }
            for j in r.json["application_commands"] {
                let app = j["application_id"].id, id = j["id"].id, version = j["version"].text, name = j["name"].text, guild = j["guild_id"].id
                let type = j["type"].int ?? 1
                guard type == 1 else { contextual.append((id, app, version, name, type, apps[app] ?? "", guild)); continue }
                func add(_ path: [String], _ about: String, _ options: JSON, _ types: [Int]) {
                    let subs = options.filter { ($0["type"].int ?? 0) <= 2 }
                    if subs.isEmpty {
                        let o = options.map { Option(name: $0["name"].text, about: $0["description"].text, type: $0["type"].int ?? 3, required: $0["required"].bool, choices: $0["choices"].map { ($0["name"].text, $0["value"].string.map { s in Double(s) != nil && s.first != "\"" ? s as Any : s } ?? "") }) }
                        list.append(Command(id: id, application: app, version: version, path: path, about: about, options: o, app: apps[app] ?? "", groupTypes: types, guild: guild))
                    } else { for s in subs { add(path + [s["name"].text], s["description"].text, s["options"], types + [s["type"].int ?? 1]) } }
                }
                add([name], j["description"].text, j["options"], [])
            }
            cache = (c.id, list)
            done()
        }
    }

    static func contextMenu(type: Int, target: Snowflake, in c: Channel) -> [NSMenuItem] {
        guard cache?.channel == c.id else { load(c) {}; return [] }
        return contextual.filter { $0.type == type }.map { k in
            MenuItem("\(k.name) (\(k.app))") {
                var d: [String: Any] = ["id": String(k.id), "type": type, "name": k.name, "version": k.version, "target_id": String(target), "options": [Any](), "attachments": [Any]()]
                if k.guild != 0 { d["guild_id"] = String(k.guild) }
                Actions.interact(2, application: k.application, channel: c, data: d)
            }
        }
    }

    static func suggestions(_ q: String, in c: Channel, _ again: @escaping () -> Void) -> [Completer.Suggestion] {
        load(c, again)
        var out: [Completer.Suggestion] = []
        if cache?.channel == c.id {
            for k in cache!.list {
                let n = k.path.joined(separator: " ")
                guard n.lowercased().contains(q) else { continue }
                let fields = k.options.filter(\.required).map { " \($0.name):" }.joined()
                out.append(.init(title: "/" + n, detail: k.about + (k.app.isEmpty ? "" : " — " + k.app), symbol: "terminal", insert: "/" + n + fields + " ", markup: nil))
            }
        }
        for (n, d, _) in builtIn where n.hasPrefix(q) { out.append(.init(title: "/" + n, detail: d, symbol: "text.bubble", insert: "/" + n + " ", markup: nil)) }
        return Array(out.sorted { ($0.title.dropFirst().lowercased().hasPrefix(q) ? 0 : 1, $0.title) < ($1.title.dropFirst().lowercased().hasPrefix(q) ? 0 : 1, $1.title) }.prefix(25))
    }

    /// Returns nil when the text isn't a command, or whether it was sent.
    static func run(_ s: String, in c: Channel) -> Bool? {
        let body = String(s.dropFirst())
        for (n, _, suffix) in builtIn where body == n || body.hasPrefix(n + " ") {
            let rest = body.dropFirst(n.count).trimmingCharacters(in: .whitespaces)
            switch n {
            case "me": Actions.send("_\(rest)_", to: c)
            case "spoiler": Actions.send("||\(rest)||", to: c)
            case "nick":
                guard c.guildID != 0 else { return nil }
                API.shared.patch("/guilds/\(c.guildID)/members/@me", ["nick": rest]) { if !$0.ok { Alert.show("Couldn't change your nickname", $0.problem) } }
            default: Actions.send(rest + suffix, to: c)
            }
            return true
        }
        guard cache?.channel == c.id, let k = cache!.list.filter({ body == $0.path.joined(separator: " ") || body.hasPrefix($0.path.joined(separator: " ") + " ") }).max(by: { $0.path.count < $1.path.count }) else { return nil }
        let rest = String(body.dropFirst(k.path.joined(separator: " ").count))

        // Find every known "name:" and take the text up to the next one.
        var found: [(Option, Range<String.Index>)] = []
        for o in k.options { if let r = rest.range(of: " \(o.name):") { found.append((o, r)) } }
        found.sort { $0.1.lowerBound < $1.1.lowerBound }
        var options: [[String: Any]] = []
        for (i, (o, r)) in found.enumerated() {
            let raw = rest[r.upperBound..<(i + 1 < found.count ? found[i + 1].1.lowerBound : rest.endIndex)].trimmingCharacters(in: .whitespaces)
            if raw.isEmpty { continue }
            var v: Any = o.choices.first { $0.name.lowercased() == raw.lowercased() }?.value ?? raw
            switch o.type {
            case 4: v = Int("\(v)") ?? v
            case 5: v = ["true", "yes", "on", "1"].contains(raw.lowercased())
            case 10: v = Double("\(v)") ?? v
            case 6, 7, 8, 9: v = raw.filter(\.isNumber)
            default: break
            }
            options.append(["type": o.type, "name": o.name, "value": v])
        }
        if found.isEmpty, k.options.count == 1, !rest.trimmingCharacters(in: .whitespaces).isEmpty { options = [["type": k.options[0].type, "name": k.options[0].name, "value": rest.trimmingCharacters(in: .whitespaces)]] }
        let missing = k.options.filter { o in o.required && !options.contains { $0["name"] as? String == o.name } }
        guard missing.isEmpty else { Alert.show("/\(k.path.joined(separator: " ")) needs more", missing.map { "\($0.name): \($0.about)" }.joined(separator: "\n")); return false }
        for (name, type) in zip(k.path.dropFirst(), k.groupTypes).reversed() { options = [["type": type, "name": name, "options": options]] }
        var data: [String: Any] = ["id": String(k.id), "type": 1, "name": k.path[0], "version": k.version, "options": options, "attachments": [Any]()]
        if k.guild != 0 { data["guild_id"] = String(k.guild) }
        Actions.interact(2, application: k.application, channel: c, data: data)
        return true
    }
}
