import AppKit

/// Things the user does to messages, people and servers.
enum Actions {
    private static var store: Store { .shared }
    private static var api: API { .shared }

    private static func report(_ title: String) -> API.Handler { { if !$0.ok { Alert.show(title, $0.problem) } } }

    // MARK: Messages

    struct Upload { var file: URL; var name: String; var spoiler = false; var about = "" }

    static func send(_ text: String, to channel: Channel, reply: Message? = nil, ping: Bool = true, uploads: [Upload] = [], stickers: [Sticker] = [], silent: Bool = false, extra: [String: Any] = [:]) {
        var text = text, silent = silent
        if text.hasPrefix("@silent ") { silent = true; text.removeFirst(8) }
        let m = Message(sending: text, channel: channel.id, author: store.me, nonce: .nonce(), reply: reply)
        m.guildID = channel.guildID
        if !stickers.isEmpty { let e = Message.Extras(); e.stickers = stickers; m.extras = e }
        if !uploads.isEmpty, text.isEmpty { m.content = uploads.count == 1 ? "Uploading \(uploads[0].name)…" : "Uploading \(uploads.count) files…" }
        store.addPending(m)
        var body: [String: Any] = ["content": text, "nonce": String(m.nonce), "tts": false, "flags": silent ? 4096 : 0]
        if let reply {
            body["message_reference"] = ["channel_id": String(channel.id), "message_id": String(reply.id)]
            if !ping { body["allowed_mentions"] = ["parse": ["users", "roles", "everyone"], "replied_user": false] as [String: Any] }
        }
        if !stickers.isEmpty { body["sticker_ids"] = stickers.map { String($0.id) } }
        body.merge(extra) { $1 }
        pending[m.nonce] = (m, body, uploads)
        deliver(m)
    }

    private static var pending: [Snowflake: (Message, [String: Any], [Upload])] = [:]

    static func retry(_ m: Message) {
        guard pending[m.nonce] != nil else { return }
        m.delivery = .sending
        store.emit(.messages(m.channelID, .updated(m.id)))
        deliver(m)
    }

    static func discard(_ m: Message) { pending[m.nonce] = nil; store.discard(m) }

    private static func deliver(_ m: Message) {
        guard let (_, body, uploads) = pending[m.nonce] else { return }
        func post(_ body: [String: Any]) {
            api.post("/channels/\(m.channelID)/messages", body) { r in
                if r.ok { pending[m.nonce] = nil; store.confirm(m, with: r.json) } else { store.markFailed(m); Alert.show("Couldn't send your message", r.problem) }
            }
        }
        if uploads.isEmpty { post(body); return }
        upload(uploads, channel: m.channelID, progress: { f in
            if m.content.hasPrefix("Uploading ") { m.content = "Uploading… \(Int(f * 100))%"; store.emit(.messages(m.channelID, .updated(m.id))) }
        }) { list, problem in
            guard let list else { store.markFailed(m); Alert.show("Upload failed", problem); return }
            var b = body
            b["attachments"] = list
            post(b)
        }
    }

    static func upload(_ files: [Upload], channel: Snowflake, progress: @escaping (Double) -> Void, _ done: @escaping ([[String: Any]]?, String) -> Void) {
        let sizes = files.map { (try? FileManager.default.attributesOfItem(atPath: $0.file.path)[.size] as? Int) ?? 0 }
        api.post("/channels/\(channel)/attachments", ["files": files.enumerated().map { ["id": String($0.offset), "filename": $0.element.name, "file_size": sizes[$0.offset]] as [String: Any] }]) { r in
            guard r.ok else { done(nil, r.problem); return }
            var out: [[String: Any]] = []
            var fractions = [Double](repeating: 0, count: files.count)
            let total = Double(max(1, sizes.reduce(0, +)))
            var left = files.count, failed = false
            for (i, slot) in r.json["attachments"].enumerated() where i < files.count {
                let f = files[i]
                var a: [String: Any] = ["id": String(i), "filename": (f.spoiler ? "SPOILER_" : "") + f.name, "uploaded_filename": slot["upload_filename"].text]
                if !f.about.isEmpty { a["description"] = f.about }
                out.append(a)
                _ = api.upload(f.file, to: slot["upload_url"].text, progress: { fractions[i] = $0; progress(zip(fractions, sizes).reduce(0) { $0 + $1.0 * Double($1.1) } / total) }) { ok in
                    if !ok { failed = true }
                    left -= 1
                    if left == 0 { failed ? done(nil, "One of the files didn't make it.") : done(out, "") }
                }
            }
        }
    }

    static func edit(_ m: Message, _ text: String) {
        api.patch("/channels/\(m.channelID)/messages/\(m.id)", ["content": text], report("Couldn't edit the message"))
    }

    static func delete(_ m: Message) { api.delete("/channels/\(m.channelID)/messages/\(m.id)", report("Couldn't delete the message")) }

    static func pin(_ m: Message, _ on: Bool) {
        let path = "/channels/\(m.channelID)/messages/pins/\(m.id)"
        if on { api.put(path, nil, report("Couldn't pin the message")) } else { api.delete(path, report("Couldn't unpin the message")) }
        m.pinned = on
    }

    static func react(_ m: Message, _ e: Emoji, _ on: Bool) {
        let path = "/channels/\(m.channelID)/messages/\(m.id)/reactions/\(API.escape(e.apiName))/@me"
        m.react(e, me: true, delta: on ? 1 : -1)
        store.emit(.messages(m.channelID, .updated(m.id)))
        let undo: API.Handler = { r in
            guard !r.ok else { return }
            m.react(e, me: true, delta: on ? -1 : 1)
            store.emit(.messages(m.channelID, .updated(m.id)))
            Alert.show("Couldn't react", r.problem)
        }
        if on { api.put(path, nil, undo) } else { api.delete(path, undo) }
    }

    static func toggle(_ m: Message, _ e: Emoji) { react(m, e, !(m.reactions.first { $0.emoji == e }?.me ?? false)) }

    static func forward(_ m: Message, to c: Channel, note: String) {
        let body: [String: Any] = ["content": "", "nonce": String(Snowflake.nonce()), "message_reference": ["type": 1, "channel_id": String(m.channelID), "message_id": String(m.id), "guild_id": store.channels[m.channelID].flatMap { $0.guildID == 0 ? nil : String($0.guildID) as Any } ?? NSNull()] as [String: Any]]
        api.post("/channels/\(c.id)/messages", body) { r in
            if !r.ok { Alert.show("Couldn't forward the message", r.problem) } else if !note.isEmpty { send(note, to: c) }
        }
    }

    static func vote(_ m: Message, _ answers: [Int]) {
        api.put("/channels/\(m.channelID)/polls/\(m.id)/answers/@me", ["answer_ids": answers.map(String.init)], report("Couldn't vote"))
    }

    static func startThread(_ c: Channel, from m: Message?, name: String, _ then: @escaping (Channel) -> Void) {
        let path = m.map { "/channels/\(c.id)/messages/\($0.id)/threads" } ?? "/channels/\(c.id)/threads"
        var body: [String: Any] = ["name": name, "auto_archive_duration": 4320]
        if m == nil { body["type"] = 11 }
        api.post(path, body) { r in
            guard r.ok else { Alert.show("Couldn't start the thread", r.problem); return }
            store.noteThread(r.json)
            if let t = store.channels[r.json["id"].id] { then(t) }
        }
    }

    static func typing(_ c: Channel) { if UserDefaults.standard.object(forKey: "sendTyping") as? Bool ?? true { api.post("/channels/\(c.id)/typing") } }

    // MARK: Interactions

    static func interact(_ type: Int, application: Snowflake, channel: Channel, message: Message? = nil, data: [String: Any]) {
        var body: [String: Any] = ["type": type, "application_id": String(application), "channel_id": String(channel.id), "session_id": store.sessionID, "data": data, "nonce": String(Snowflake.nonce())]
        if channel.guildID != 0 { body["guild_id"] = String(channel.guildID) }
        if let message { body["message_id"] = String(message.id); body["message_flags"] = Int(message.flags) }
        api.post("/interactions", body, report("The app didn't respond"))
    }

    static func press(_ c: Component, in m: Message, values: [String]? = nil) {
        guard let channel = store.channels[m.channelID] else { return }
        var data: [String: Any] = ["component_type": c.type, "custom_id": c.customID ?? ""]
        if let values { data["values"] = values }
        let app = m.extras?.applicationID ?? 0
        interact(3, application: app != 0 ? app : m.author.id, channel: channel, message: m, data: data)
    }

    // MARK: People

    static func openDM(_ user: Snowflake, _ then: @escaping (Channel) -> Void) {
        if let c = store.privateChannels.first(where: { $0.type == .dm && $0.recipients.first == user }) { then(c); return }
        api.post("/users/@me/channels", ["recipients": [String(user)]]) { r in
            guard r.ok else { Alert.show("Couldn't open the conversation", r.problem); return }
            store.adopt(r.json)
            if let c = store.channels[r.json["id"].id] { then(c) }
        }
    }

    static func createGroup(_ users: [Snowflake], _ then: @escaping (Channel) -> Void) {
        api.post("/users/@me/channels", ["recipients": users.map(String.init)]) { r in
            guard r.ok else { Alert.show("Couldn't create the group", r.problem); return }
            store.adopt(r.json)
            if let c = store.channels[r.json["id"].id] { then(c) }
        }
    }

    static func addFriend(_ username: String, _ then: @escaping (Response) -> Void) {
        let p = username.split(separator: "#")
        api.post("/users/@me/relationships", ["username": String(p.first ?? ""), "discriminator": p.count > 1 ? Int(p[1]) as Any : NSNull()], then)
    }
    static func befriend(_ id: Snowflake) { api.put("/users/@me/relationships/\(id)", [String: Any](), report("Couldn't send the request")) }
    static func unfriend(_ id: Snowflake) { api.delete("/users/@me/relationships/\(id)", report("That didn't work")) }
    static func block(_ id: Snowflake) { api.put("/users/@me/relationships/\(id)", ["type": 2], report("Couldn't block this person")) }

    // MARK: Channels and servers

    static func close(_ c: Channel) { api.delete("/channels/\(c.id)", report(c.type == .group ? "Couldn't leave the group" : "Couldn't close the conversation")) }
    static func leaveThread(_ c: Channel) { api.delete("/channels/\(c.id)/thread-members/@me", report("Couldn't leave the thread")) }
    static func joinThread(_ c: Channel) { api.put("/channels/\(c.id)/thread-members/@me", nil, report("Couldn't join the thread")) }
    static func leave(_ g: Guild) { api.send("DELETE", "/users/@me/guilds/\(g.id)", body: ["lurking": false], report("Couldn't leave the server")) }

    static func createInvite(_ c: Channel, _ then: @escaping (String) -> Void) {
        api.post("/channels/\(c.id)/invites", ["max_age": 604800, "max_uses": 0, "temporary": false] as [String: Any]) { r in
            guard r.ok else { Alert.show("Couldn't create an invite", r.problem); return }
            then("https://discord.gg/" + r.json["code"].text)
        }
    }

    /// Accepts a full link or just the code.
    static func inviteCode(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        for p in ["discord.gg/", "discord.com/invite/", "discordapp.com/invite/"] { if let r = t.range(of: p) { return String(t[r.upperBound...].prefix { $0 != "?" && $0 != "/" && $0 != " " }) } }
        return t.isEmpty || t.contains("/") || t.contains(" ") ? nil : t
    }

    static func join(_ code: String) {
        api.get("/invites/\(API.escape(code))", ["with_counts": "true"]) { r in
            guard r.ok else { Alert.show("This invite doesn't work", r.problem); return }
            let name = r.json["guild"]["name"].string ?? r.json["channel"]["name"].string ?? "this group"
            let id = r.json["guild"]["id"].id
            if store.guilds[id] != nil { Navigator.shared?.open(guild: id); return }
            let members = r.json["approximate_member_count"].int ?? 0, online = r.json["approximate_presence_count"].int ?? 0
            Alert.confirm("Join \(name)?", "\(members.formatted()) members, \(online.formatted()) online.", "Join", destructive: false) {
                api.post("/invites/\(API.escape(code))", ["session_id": store.sessionID]) { r in
                    guard r.ok else { Alert.show("Couldn't join", r.problem); return }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { Navigator.shared?.open(guild: id) }
                }
            }
        }
    }

    static func createServer(_ name: String) {
        api.post("/guilds", ["name": name]) { r in
            guard r.ok else { Alert.show("Couldn't create the server", r.problem); return }
            let id = r.json["id"].id
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { Navigator.shared?.open(guild: id) }
        }
    }

    // MARK: Moderation

    static func moderate(_ g: Guild, _ user: Snowflake, _ body: [String: Any]) { api.patch("/guilds/\(g.id)/members/\(user)", body, report("That didn't work")) }
    static func kick(_ g: Guild, _ user: Snowflake) { api.delete("/guilds/\(g.id)/members/\(user)", report("Couldn't kick this person")) }
    static func ban(_ g: Guild, _ user: Snowflake) { api.put("/guilds/\(g.id)/bans/\(user)", ["delete_message_seconds": 0], report("Couldn't ban this person")) }

    static func stage(_ g: Guild, _ c: Channel, _ user: Snowflake, speaks: Bool) { api.patch("/guilds/\(g.id)/voice-states/\(user)", ["channel_id": String(c.id), "suppress": !speaks] as [String: Any], report("That didn't work")) }
    /// Starts a stage, or says what it's about now.
    static func stage(_ c: Channel, topic: String, live: Bool) {
        if live { api.patch("/stage-instances/\(c.id)", ["topic": topic], report("Couldn't change the topic")) } else { api.post("/stage-instances", ["channel_id": String(c.id), "topic": topic, "privacy_level": 2] as [String: Any], report("Couldn't start the stage")) }
    }
    static func endStage(_ c: Channel) { api.delete("/stage-instances/\(c.id)", report("Couldn't end the stage")) }

    static func copy(_ s: String) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s, forType: .string) }

    static func link(_ m: Message) -> String { "https://discord.com/channels/\(store.channels[m.channelID].map { $0.guildID == 0 ? "@me" : String($0.guildID) } ?? "@me")/\(m.channelID)/\(m.id)" }

    static func save(_ url: String, as name: String) {
        let p = NSSavePanel()
        p.nameFieldStringValue = name
        p.begin { r in
            guard r == .OK, let to = p.url, let u = URL(string: url) else { return }
            URLSession.shared.downloadTask(with: u) { file, _, error in
                let moved = file.map { f in try? FileManager.default.removeItem(at: to); return (try? FileManager.default.moveItem(at: f, to: to)) != nil } ?? false
                DispatchQueue.main.async { if !moved { Alert.show("Couldn't save the file", error?.localizedDescription ?? "The download didn't finish.") } }
            }.resume()
        }
    }
}

extension Store {
    /// Adds a private channel returned by REST before the gateway announces it.
    func adopt(_ j: JSON) { adoptPrivate(j) }
}
