import AVFoundation
import AppKit

/// Short sounds that everybody in a voice channel hears.
final class Soundboard: NSObject, AVAudioPlayerDelegate {
    static let shared = Soundboard()

    struct Sound {
        var id: Snowflake, guild: Snowflake, name: String, emoji: Emoji?, volume: Double, available: Bool
        init(_ j: JSON, guild g: Snowflake) {
            id = j["sound_id"].id
            guild = g
            name = j["name"].text
            volume = j["volume"].double ?? 1
            available = !j["available"].exists || j["available"].bool
            emoji = j["emoji_id"].id != 0 ? Emoji(id: j["emoji_id"].id, name: "") : j["emoji_name"].string.map { Emoji(id: 0, name: $0) }
        }
        var url: String { "\(Endpoint.cdn)/soundboard-sounds/\(id)" }
    }

    /// Loaded when somebody looks, and dropped with the window. Guild 0 has the ones that are always there.
    private var cache: [Snowflake: [Sound]] = [:]
    private var players: [AVAudioPlayer] = []

    func load(_ guild: Snowflake, _ then: @escaping ([Sound]?, String) -> Void) {
        if let c = cache[guild] { then(c, ""); return }
        API.shared.get(guild == 0 ? "/soundboard-default-sounds" : "/guilds/\(guild)/soundboard-sounds") { [weak self] r in
            guard r.ok else { then(nil, r.problem); return }
            let l = (guild == 0 ? r.json : r.json["items"]).map { Sound($0, guild: guild) }
            self?.cache[guild] = l
            then(l, "")
        }
    }

    func changed(_ guild: Snowflake) { cache[guild] = nil; Store.shared.emit(.guild(guild)) }
    func forget() { cache = [:] }

    func send(_ s: Sound, in c: Channel) {
        var body: [String: Any] = ["sound_id": String(s.id)]
        if s.guild != 0 { body["source_guild_id"] = String(s.guild) }
        API.shared.post("/channels/\(c.id)/send-soundboard-sound", body) { if !$0.ok { Alert.show("Couldn't play that sound", $0.problem) } }
    }

    /// Discord doesn't mix these into the call: every app plays them for itself.
    func heard(_ d: JSON) {
        let v = Voice.shared, id = d["sound_id"].id, from = d["user_id"].id
        guard id != 0, let c = v.channel, c.id == d["channel_id"].id, !v.deafened, !Store.shared.isBlocked(from) else { return }
        play("\(Endpoint.cdn)/soundboard-sounds/\(id)", volume: Float(d["sound_volume"].double ?? 1) * (from == Store.shared.me.id ? 1 : v.volume(of: from)))
    }

    func play(_ url: String, volume: Float) {
        ImageLoader.shared.data(url) { d in
            let copy = d.map { Data($0) }
            DispatchQueue.main.async {
                guard let copy, self.players.count < 8, let p = try? AVAudioPlayer(data: copy) else { return }
                p.volume = min(1, max(0, volume))
                p.currentDevice = Voice.shared.outputDevice
                p.delegate = self
                self.players.append(p)
                self.played += 1
                if Endpoint.mock == nil { p.play() } else { self.players.removeLast() }
            }
        }
    }
    /// For the test console.
    private(set) var played = 0
    func audioPlayerDidFinishPlaying(_ p: AVAudioPlayer, successfully: Bool) { players.removeAll { $0 === p } }
}

/// The board itself, in a popover.
final class SoundboardView: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private enum Row { case heading(String), sounds([Soundboard.Sound]) }
    private let channel: Channel
    private let search = SearchField("Search sounds")
    private let table = ListTable()
    private var groups: [(String, [Soundboard.Sound])] = []
    private var rows: [Row] = [.heading("Loading…")]

    static func show(for c: Channel, from v: NSView) {
        let p = NSPopover()
        p.behavior = .transient
        p.contentViewController = SoundboardView(c)
        p.show(relativeTo: v.bounds, of: v, preferredEdge: .maxY)
    }

    private init(_ c: Channel) { channel = c; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        view = Backdrop(frame: CGRect(x: 0, y: 0, width: 400, height: 360))
        preferredContentSize = view.frame.size
        search.delegate = self
        table.dataSource = self
        table.delegate = self
        let scroll = table.scrolling()
        for x in [search, scroll] { x.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(x) }
        NSLayoutConstraint.activate([
            search.topAnchor.constraint(equalTo: view.topAnchor, constant: 12), search.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12), search.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            scroll.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 6), scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8), scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8), scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -8),
        ])
        let name = Store.shared.guilds[channel.guildID]?.name ?? ""
        var problem = ""
        let done = { [weak self] in
            guard let self else { return }
            self.groups.sort { a, _ in a.0 == name }
            self.filter()
            if self.groups.allSatisfy({ $0.1.isEmpty }), !problem.isEmpty { self.rows = [.heading(problem)]; self.table.reloadData() }
        }
        for (g, title) in [(channel.guildID, name), (0, "Sounds from Discord")] where g != 0 || title != "" {
            if g == 0, title == name { continue }
            Soundboard.shared.load(g) { [weak self] l, p in self?.groups.append((title, l ?? [])); if !p.isEmpty { problem = p }; done() }
        }
    }

    override func viewDidDisappear() { super.viewDidDisappear(); Soundboard.shared.forget() }

    func controlTextDidChange(_ n: Notification) { filter() }
    private func filter() {
        let q = search.stringValue.lowercased()
        rows = []
        for (n, l) in groups {
            let l = l.filter { q.isEmpty || $0.name.lowercased().contains(q) }
            guard !l.isEmpty else { continue }
            rows.append(.heading(n))
            for i in stride(from: 0, to: l.count, by: 3) { rows.append(.sounds(Array(l[i..<min(i + 3, l.count)]))) }
        }
        if rows.isEmpty { rows = [.heading(q.isEmpty ? "No sounds here" : "Nothing found")] }
        table.reloadData()
    }

    func numberOfRows(in t: NSTableView) -> Int { rows.count }
    func tableView(_ t: NSTableView, heightOfRow r: Int) -> CGFloat { if case .heading = rows[r] { 28 } else { 44 } }
    func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row: Int) -> NSView? {
        let v = t.makeView(withIdentifier: .init("s"), owner: nil) as? SoundRow ?? SoundRow("s")
        switch rows[row] { case .heading(let h): v.show(h, []) ; case .sounds(let l): v.show("", l) }
        v.picked = { [weak self] s in if let self { Soundboard.shared.send(s, in: self.channel) } }
        return v
    }

    private final class SoundRow: HoverCell {
        private var title = "", buttons: [FlatButton] = []
        var picked: (Soundboard.Sound) -> Void = { _ in }
        func show(_ t: String, _ l: [Soundboard.Sound]) {
            title = t
            buttons.forEach { $0.removeFromSuperview() }
            buttons = l.map { s in
                let b = FlatButton((s.emoji.flatMap { $0.id == 0 ? $0.name + " " : nil } ?? "") + s.name, look: .filled, tip: s.name) { [weak self] in self?.picked(s) }
                b.isEnabled = s.available
                addSubview(b)
                return b
            }
            needsLayout = true
            needsDisplay = true
        }
        override func layout() {
            super.layout()
            let w = (bounds.width - 16) / 3
            for (i, b) in buttons.enumerated() { b.frame = CGRect(x: 2 + CGFloat(i) * (w + 6), y: 3, width: w, height: 38) }
        }
        override func draw(_ d: NSRect) { title.draw(in: CGRect(x: 4, y: 8, width: bounds.width - 8, height: 16), Theme.font(-1.5, .semibold), Theme.secondary) }
    }
}
