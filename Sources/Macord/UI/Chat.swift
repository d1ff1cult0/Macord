import AppKit

/// One channel: its messages, and the composer floating over them.
final class ChatController: NSViewController, MessageListDelegate, ComposerDelegate {
    let list = MessageList()
    let composer = Composer()
    private let banner = NSGlassEffectView()
    private var bannerButton: NSButton!
    private let present = NSGlassEffectView()
    private var presentButton: NSButton!
    private let notice = NSTextField(wrappingLabelWithString: "")
    private let call = CallView()
    private(set) var channel: Channel?
    /// Where unread messages started when the channel was opened.
    private var newAfter: Snowflake = 0
    private var newCount = 0
    private var target: Snowflake = 0
    private var typingTimer: Timer?

    override func loadView() {
        view = DropView { [weak self] in self?.composer.attach($0) }
        list.delegate = self
        composer.delegate = self
        list.onType = { [weak self] in self?.composer.type($0) }
        list.autoresizingMask = [.width, .height]
        view.addSubview(list)
        call.isHidden = true
        view.addSubview(call)
        view.addSubview(composer)

        bannerButton = pill(banner, #selector(readAll))
        presentButton = pill(present, #selector(goToPresent))
        presentButton.title = "Jump to newest"
        presentButton.image = Theme.symbol("arrow.down", 11)
        presentButton.imagePosition = .imageLeading
        notice.alignment = .center
        notice.textColor = Theme.secondary
        notice.font = Theme.font()
        view.addSubview(notice)
        Store.shared.observe(self) { [weak self] in self?.changed($0) }
    }

    private func pill(_ g: NSGlassEffectView, _ a: Selector) -> NSButton {
        let b = NSButton(title: "", target: self, action: a)
        b.isBordered = false
        b.font = Theme.font(-1, .medium)
        g.contentView = b
        g.cornerRadius = 15
        g.isHidden = true
        view.addSubview(g)
        return b
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let b = view.bounds, safe = view.safeAreaInsets
        let ch = composer.fittingHeight
        composer.frame = CGRect(x: 14, y: 4, width: b.width - 28, height: ch)
        composer.needsLayout = true
        let callHeight = call.isHidden ? 0 : call.preferredHeight(in: b.size)
        call.frame = CGRect(x: 0, y: b.height - safe.top - callHeight, width: b.width, height: callHeight)
        list.frame = CGRect(x: 0, y: 0, width: b.width, height: b.height - (callHeight > 0 ? callHeight + safe.top : 0))
        list.topInset = callHeight > 0 ? 0 : safe.top
        list.bottomInset = ch + 6
        let bw = bannerButton.fittingSize.width + 30
        banner.frame = CGRect(x: (b.width - bw) / 2, y: list.frame.maxY - (callHeight > 0 ? 0 : safe.top) - 40, width: bw, height: 30)
        let pw = presentButton.fittingSize.width + 30
        present.frame = CGRect(x: (b.width - pw) / 2, y: ch + 14, width: pw, height: 30)
        notice.frame = CGRect(x: 60, y: b.midY - 40, width: b.width - 120, height: 80)
    }

    // MARK: Opening

    func open(_ c: Channel?, at message: Snowflake = 0) {
        let store = Store.shared
        if let old = channel, old.id != c?.id { store.shrinkLog(old.id) }
        let same = channel?.id == c?.id && c != nil
        channel = c
        target = message
        guard let c else { composer.open(nil); list.show([], guild: nil, newAfter: 0, reset: true); return }
        if !same {
            let unread = store.isUnread(c)
            newAfter = unread ? store.readStates[c.id]?.lastRead ?? 0 : 0
            newCount = 0
            composer.open(c)
            list.header = Beginning(c)
        }
        refreshCall()
        if message != 0 {
            store.load(c.id, around: message) { [weak self] in
                guard let self, self.channel?.id == c.id else { return }
                self.render(reset: !same)
                self.list.scroll(to: message)
                self.target = 0
                self.updatePills()
            }
        } else {
            if store.log(c.id).hasNewer { store.reload(c.id) }
            store.loadIfNeeded(c.id)
            render(reset: !same)
        }
        view.needsLayout = true
        typing()
        view.window?.makeFirstResponder(composer.text)
    }

    /// Lets go of the message list while the window is closed.
    func unload() { list.show([], guild: nil, newAfter: 0, reset: true); list.releaseMemory() }
    func reload() { render(reset: true) }

    private func render(reset: Bool = false) {
        guard let c = channel else { return }
        let log = Store.shared.log(c.id)
        list.header?.isHidden = log.hasOlder || !log.loaded
        list.show(log.messages, guild: Store.shared.guilds[c.guildID], newAfter: newAfter, reset: reset)
        if newAfter != 0, newCount == 0 { newCount = log.messages.filter { $0.id > newAfter }.count }
        notice.isHidden = log.loaded || !log.messages.isEmpty
        if !log.loaded, log.loading { notice.stringValue = "" }
        updatePills()
        acknowledge()
    }

    private func changed(_ change: Change) {
        guard let c = channel, view.window != nil else { return }
        switch change {
        case .messages(c.id, let m):
            switch m {
            case .updated(let id): list.refresh(id)
            case .replaced(let old, let new): list.refresh(old); list.refresh(new.id)
            case .failed(let problem):
                if Store.shared.log(c.id).messages.isEmpty { notice.isHidden = false; notice.stringValue = problem }
                return
            case .inserted(let m) where m.author.id == Store.shared.me.id: newAfter = 0; list.scrollToBottom()
            default: break
            }
            if case .removed(let ids) = m, let r = composer.reply, ids.contains(r.id) { composer.cancelModes() }
            render()
        case .typing(c.id): typing()
        case .members(let g) where g == c.guildID, .guild(let g) where g == c.guildID: list.invalidate(); render(); composer.update()
        case .channel(c.id): composer.update()
        case .relationships: render()
        case .ready:
            guard Store.shared.channels[c.id] != nil else { Navigator.shared?.openHome(); return }
            channel = Store.shared.channels[c.id]
            Store.shared.reload(c.id)
            composer.update()
        case .voice(let g) where g == c.guildID: refreshCall()
        case .call(c.id): refreshCall()
        default: break
        }
    }

    private func refreshCall() {
        guard let c = channel else { return }
        let show = c.type.isVoice || (c.type.isPrivate && (Store.shared.calls[c.id].map { !$0.voice.isEmpty } ?? false || Voice.shared.channel?.id == c.id))
        call.show(show ? c : nil)
        if call.isHidden == show { call.isHidden = !show; view.needsLayout = true }
    }
    func voiceChanged() { refreshCall(); if !call.isHidden { call.refresh() } }

    // MARK: Reading

    /// Marks the channel read once its newest message has been seen.
    func acknowledge() {
        guard let c = channel, view.window != nil, view.window!.isKeyWindow, list.isAtBottom, !Store.shared.log(c.id).hasNewer, Store.shared.log(c.id).loaded else { return }
        Store.shared.acknowledge(c)
    }
    var isReading: Bool { view.window?.isKeyWindow ?? false && !view.isHiddenOrHasHiddenAncestor && list.isAtBottom && !(channel.map { Store.shared.log($0.id).hasNewer } ?? true) }

    private func updatePills() {
        guard let c = channel else { return }
        let log = Store.shared.log(c.id)
        let showNew = newCount > 0 && newAfter != 0
        if showNew { bannerButton.title = "\(newCount >= 50 ? "50+" : String(newCount)) new since \(Theme.stamp(newAfter.date)) — mark as read" }
        let hideBanner = !showNew
        let hidePresent = list.isAtBottom && !log.hasNewer || !log.loaded
        if banner.isHidden != hideBanner || present.isHidden != hidePresent { banner.isHidden = hideBanner; present.isHidden = hidePresent; view.needsLayout = true } else if showNew { view.needsLayout = true }
    }

    @objc private func readAll() {
        newAfter = 0
        newCount = 0
        if let c = channel { Store.shared.acknowledge(c) }
        render()
    }

    @objc func goToPresent() {
        guard let c = channel else { return }
        if Store.shared.log(c.id).hasNewer { list.scrollToBottom(); Store.shared.reload(c.id) } else { list.scrollToBottom() }
        updatePills()
        acknowledge()
    }

    private func typing() {
        typingTimer?.invalidate()
        typingTimer = nil
        guard let c = channel else { return }
        let names = Store.shared.typists(c.id).compactMap { Store.shared.user($0) }.filter { $0.id != Store.shared.me.id }.map { Store.shared.name($0, in: c.guildID) }
        let line = switch names.count {
        case 0: ""
        case 1: "\(names[0]) is typing…"
        case 2: "\(names[0]) and \(names[1]) are typing…"
        case 3: "\(names[0]), \(names[1]) and \(names[2]) are typing…"
        default: "Several people are typing…"
        }
        composer.show(typing: line)
        if !names.isEmpty { typingTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: false) { [weak self] _ in self?.typing() } }
    }

    // MARK: Composer

    func composerResized() { view.needsLayout = true }
    func composerCancelled() { if list.isAtBottom { readAll() } else { goToPresent() } }
    func composerEditLast() {
        guard let c = channel, let m = Store.shared.log(c.id).messages.last(where: { $0.author.id == Store.shared.me.id && $0.delivery == .sent && !$0.isSystem }) else { return }
        composer.begin(editing: m)
        list.scroll(to: m.id, highlight: false)
    }

    // MARK: List

    func listNeedsOlder(_ l: MessageList) { if let c = channel, target == 0 { Store.shared.loadOlder(c.id) } }
    func listNeedsNewer(_ l: MessageList) { if let c = channel, target == 0 { Store.shared.loadNewer(c.id) } }
    func listScrolled(_ l: MessageList) { updatePills(); acknowledge() }

    func list(_ l: MessageList, text a: TextAction, in m: Message, view v: NSView, rect: CGRect) {
        guard let n = Navigator.shared else { return }
        switch a.kind {
        case .link(let s): n.open(link: s)
        case .user(let id): if let u = Store.shared.user(id) { n.profile(u, from: v, rect: rect) }
        case .channel(let id): if let c = Store.shared.channels[id] { n.open(c) }
        case .message(let g, let c, let id): n.jump(guild: g, channel: c, message: id)
        case .role, .spoiler, .timestamp: break
        }
    }

    func list(_ l: MessageList, hit: Hit, in m: Message, view v: NSView, rect: CGRect) {
        guard let c = channel, let n = Navigator.shared else { return }
        switch hit {
        case .profile(let u): if !u.isWebhook { n.profile(u, from: v, rect: rect) }
        case .image(let i):
            let source = m.extras?.forwarded ?? m
            MediaViewer.show(source.attachments.filter(\.isImage).map { .init(url: $0.url, preview: $0.proxyURL, name: $0.filename, width: $0.width, height: $0.height) }, at: source.attachments[..<min(i, source.attachments.count)].filter(\.isImage).count, in: n.window)
        case .embedImage(let e): MediaViewer.show([.init(url: e.url, preview: e.proxyURL, name: (e.url as NSString).lastPathComponent, width: e.width, height: e.height)], at: 0, in: n.window)
        case .video(let url, let size): MediaViewer.play(url, size, in: n.window)
        case .file(let a): Actions.save(a.url, as: a.filename)
        case .audio(let a): AudioPlayer.shared.toggle(a)
        case .reveal: break
        case .reaction(let e): Actions.toggle(m, e)
        case .addReaction: react(m, v, rect)
        case .jump(let g, let ch, let id): n.jump(guild: g, channel: ch, message: id)
        case .link(let s): n.open(link: s)
        case .button(let k):
            if let u = k.url { n.open(link: u) } else { Actions.press(k, in: m) }
        case .menu(let k): choose(k, m, v, rect)
        case .vote(let id):
            guard let p = m.extras?.poll, !p.closed else { return }
            let mine = p.answers.filter(\.mine).map(\.id)
            Actions.vote(m, p.multiple ? (mine.contains(id) ? mine.filter { $0 != id } : mine + [id]) : [id])
        case .clearVote: Actions.vote(m, [])
        case .thread(let id):
            if let t = Store.shared.channels[id] { n.open(t) }
        case .retry: Actions.retry(m)
        case .dismiss: Actions.discard(m)
        case .joinCall: Voice.shared.join(c)
        }
    }

    private func choose(_ k: Component, _ m: Message, _ v: NSView, _ rect: CGRect) {
        guard let c = channel else { return }
        let s = Store.shared
        var items: [(String, String)] = []
        switch k.type {
        case 3: items = k.options.map { ($0.label, $0.value) }
        case 8: items = s.guilds[c.guildID]?.channels.filter { s.isVisible($0) && $0.type != .category }.map { ("#" + $0.name, String($0.id)) } ?? []
        case 6: items = s.guilds[c.guildID]?.roles.map { ($0.name, String($0.id)) } ?? []
        default: items = (s.guilds[c.guildID]?.members.keys.compactMap(s.user) ?? []).prefix(50).map { (s.name($0, in: c.guildID), String($0.id)) }
        }
        if k.maxValues > 1 {
            // More than one answer needs somewhere to collect them.
            let a = NSAlert()
            a.messageText = k.placeholder ?? "Choose"
            let boxes = items.map { NSButton(checkboxWithTitle: $0.0, target: nil, action: nil) }
            for (i, o) in k.options.enumerated() where i < boxes.count && o.isDefault { boxes[i].state = .on }
            let st = NSStackView(views: boxes)
            st.orientation = .vertical
            st.alignment = .leading
            st.frame.size = st.fittingSize
            a.accessoryView = st
            a.addButton(withTitle: "Done")
            a.addButton(withTitle: "Cancel")
            guard let w = view.window else { return }
            a.beginSheetModal(for: w) { r in
                let picked = zip(boxes, items).filter { $0.0.state == .on }.map(\.1.1)
                if r == .alertFirstButtonReturn, picked.count >= k.minValues, picked.count <= k.maxValues { Actions.press(k, in: m, values: picked) }
            }
            return
        }
        NSMenu.of(items.map { i in MenuItem(i.0) { Actions.press(k, in: m, values: [i.1]) } }).popUp(positioning: nil, at: CGPoint(x: rect.minX, y: rect.maxY + 2), in: v)
    }

    private func react(_ m: Message, _ v: NSView, _ rect: CGRect? = nil) {
        guard let c = channel else { return }
        Picker.show(.emoji, for: c, from: v, rect: rect, only: true) { if case .emoji(let e) = $0 { Actions.react(m, e, true) } }
    }

    private func canReact(_ c: Channel) -> Bool { c.guildID == 0 || Store.shared.can(Permission.addReactions, in: c) }

    func hoverActions(for m: Message) -> [(symbol: String, tip: String, run: (NSView) -> Void)] {
        guard let c = channel else { return [] }
        var out: [(symbol: String, tip: String, run: (NSView) -> Void)] = []
        if canReact(c), !m.isEphemeral { out.append(("face.smiling", "Add a reaction", { [weak self] in self?.react(m, $0) })) }
        if m.author.id == Store.shared.me.id, !m.isSystem { out.append(("pencil", "Edit", { [weak self] _ in self?.composer.begin(editing: m) })) }
        if Store.shared.canSend(in: c), !m.isSystem || m.type == 7, !m.isEphemeral { out.append(("arrowshape.turn.up.left", "Reply", { [weak self] _ in self?.composer.begin(reply: m) })) }
        out.append(("ellipsis", "More", { [weak self] v in
            guard let self else { return }
            self.list(self.list, menuFor: m, hit: nil, text: nil, selection: "").popUp(positioning: nil, at: CGPoint(x: 0, y: v.isFlipped ? v.bounds.height + 4 : -4), in: v)
        }))
        return out
    }

    func list(_ l: MessageList, menuFor m: Message, hit: Hit?, text: TextAction?, selection: String) -> NSMenu {
        guard let c = channel else { return NSMenu() }
        let s = Store.shared
        if m.delivery == .failed { return NSMenu.of([MenuItem("Retry", "arrow.clockwise") { Actions.retry(m) }, MenuItem("Delete", "trash", danger: true) { Actions.discard(m) }]) }
        if case .profile(let u)? = hit, !u.isWebhook { return Menus.user(u, guild: c.guildID, voice: nil) }
        if case .user(let id)? = text?.kind, let u = s.user(id) { return Menus.user(u, guild: c.guildID, voice: nil) }
        let mine = m.author.id == s.me.id
        let manage = s.can(Permission.manageMessages, in: c) && c.guildID != 0
        var items: [NSMenuItem?] = []
        if !selection.isEmpty { items += [MenuItem("Copy", "doc.on.doc") { Actions.copy(selection) }, .separator()] }
        if case .link(let u)? = text?.kind { items += [MenuItem("Open Link", "safari") { Navigator.shared?.open(link: u) }, MenuItem("Copy Link", "link") { Actions.copy(u) }, .separator()] }
        switch hit {
        case .image(let i)?:
            if let a = (m.extras?.forwarded ?? m).attachments[safe: i] { items += [MenuItem("Save Image…", "square.and.arrow.down") { Actions.save(a.url, as: a.filename) }, MenuItem("Copy Image", "photo.on.rectangle") { MediaViewer.copy(a.url) }, MenuItem("Copy Image Link", "link") { Actions.copy(a.url) }, .separator()] }
        case .embedImage(let e)?: items += [MenuItem("Save Image…", "square.and.arrow.down") { Actions.save(e.url, as: (e.url as NSString).lastPathComponent) }, MenuItem("Copy Image Link", "link") { Actions.copy(e.url) }, .separator()]
        case .file(let a)?, .audio(let a)?: items += [MenuItem("Save File…", "square.and.arrow.down") { Actions.save(a.url, as: a.filename) }, MenuItem("Copy File Link", "link") { Actions.copy(a.url) }, .separator()]
        case .video(let u, _)?: items += [MenuItem("Save Video…", "square.and.arrow.down") { Actions.save(u, as: (URL(string: u)?.lastPathComponent) ?? "video.mp4") }, MenuItem("Copy Video Link", "link") { Actions.copy(u) }, .separator()]
        case .reaction(let e)?: items += [MenuItem("Who Reacted…", "person.2") { ReactionList.show(m, e) }, manage ? MenuItem("Remove This Reaction", "minus.circle") { API.shared.delete("/channels/\(m.channelID)/messages/\(m.id)/reactions/\(API.escape(e.apiName))") } : nil, .separator()]
        default: break
        }
        if m.isEphemeral { items += [MenuItem("Copy Text", "text.quote") { Actions.copy(m.content) }, MenuItem("Dismiss", "xmark") { s.discard(m) }]; return NSMenu.of(items) }
        if canReact(c) {
            let row = NSMenuItem()
            row.view = QuickReactions(Picker.recent.compactMap(Picker.parse).prefix(6).map { $0 }) { e in if let e { Actions.react(m, e, true) } else { DispatchQueue.main.async { [weak self] in if let self { self.react(m, self.list) } } } }
            items += [row, .separator()]
        }
        if mine, !m.isSystem { items.append(MenuItem("Edit", "pencil") { [weak self] in self?.composer.begin(editing: m) }) }
        if s.canSend(in: c) { items.append(MenuItem("Reply", "arrowshape.turn.up.left") { [weak self] in self?.composer.begin(reply: m) }) }
        if !m.isSystem { items.append(MenuItem("Forward…", "arrowshape.turn.up.right") { QuickSwitcher.show(title: "Forward to…") { to in Actions.forward(m, to: to, note: "") } }) }
        if c.guildID != 0, !c.type.isThread, !m.isSystem, s.can(Permission.publicThreads, in: c), m.extras?.threadID ?? 0 == 0 {
            items.append(MenuItem("Start a Thread…", "bubble.left.and.bubble.right") { Alert.ask("Start a thread", placeholder: "Thread name", value: String(Markdown.plain(m.content, s, guild: c.guildID).prefix(60)), button: "Create") { n in if !n.isEmpty { Actions.startThread(c, from: m, name: n) { Navigator.shared?.open($0) } } } })
        }
        items += [.separator(), m.content.isEmpty ? nil : MenuItem("Copy Text", "text.quote") { Actions.copy(m.content) }, MenuItem("Copy Message Link", "link") { Actions.copy(Actions.link(m)) }, MenuItem("Mark Unread From Here", "envelope.badge") { [weak self] in self?.newAfter = m.id - 1; s.markUnread(from: m); self?.render(reset: false) }]
        if c.guildID == 0 || s.can(Permission.pin, in: c) || manage { items.append(MenuItem(m.pinned ? "Unpin" : "Pin", m.pinned ? "pin.slash" : "pin") { Actions.pin(m, !m.pinned) }) }
        if m.embeds.count > 0, mine || manage { items.append(MenuItem("Remove Embeds", "rectangle.slash") { API.shared.patch("/channels/\(m.channelID)/messages/\(m.id)", ["flags": Int(m.flags) | 4]) }) }
        items.append(MenuItem("Read Aloud", "speaker.wave.2") { Speech.say(Markdown.plain(m.content, s, guild: c.guildID)) })
        let apps = Commands.contextMenu(type: 3, target: m.id, in: c)
        if !apps.isEmpty { items.append(MenuItem("Apps", "square.grid.2x2", submenu: apps)) }
        items.append(MenuItem("Copy Message ID", "number") { Actions.copy(String(m.id)) })
        if mine || manage {
            items += [.separator(), MenuItem("Delete…", "trash", danger: true) {
                // Shift skips the question, as in the official app.
                if NSEvent.modifierFlags.contains(.shift) { Actions.delete(m) } else { Alert.confirm("Delete this message?", "This can't be undone.", "Delete") { Actions.delete(m) } }
            }]
        }
        return NSMenu.of(items)
    }
}

/// Accepts files dropped anywhere on the conversation.
final class DropView: NSView {
    private let take: ([URL]) -> Void
    init(_ take: @escaping ([URL]) -> Void) { self.take = take; super.init(frame: .zero); registerForDraggedTypes([.fileURL]) }
    required init?(coder: NSCoder) { fatalError() }
    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation { .copy }
    override func performDragOperation(_ s: NSDraggingInfo) -> Bool {
        guard let u = s.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !u.isEmpty else { return false }
        take(u)
        return true
    }
}

/// The start of a channel's history.
private final class Beginning: NSView {
    init(_ c: Channel) {
        super.init(frame: CGRect(x: 0, y: 0, width: 400, height: 118))
        let s = Store.shared
        let icon = NSImageView(image: Theme.symbol(ChannelIcon.symbol(c), 24, .semibold))
        icon.contentTintColor = .controlAccentColor
        icon.frame = CGRect(x: 18, y: 74, width: 40, height: 36)
        let t = NSTextField(labelWithString: c.type.isPrivate ? s.title(c) : "Welcome to \(c.type.isThread ? "" : "#")\(c.name)")
        t.font = .systemFont(ofSize: 24, weight: .bold)
        t.lineBreakMode = .byTruncatingTail
        t.frame = CGRect(x: 18, y: 38, width: 360, height: 32)
        t.autoresizingMask = .width
        let d = NSTextField(labelWithString: c.type == .dm ? "This is where your conversation starts." : "This is the beginning.")
        d.textColor = Theme.secondary
        d.font = Theme.font()
        d.frame = CGRect(x: 18, y: 14, width: 360, height: 20)
        [icon, t, d].forEach(addSubview)
    }
    required init?(coder: NSCoder) { fatalError() }
}

/// A row of emoji at the top of a message's menu.
private final class QuickReactions: NSView {
    private let pick: (Emoji?) -> Void
    private let list: [Emoji]
    private var hover = -1
    private var layers: [ImageLayer] = []

    init(_ l: [Emoji], _ pick: @escaping (Emoji?) -> Void) {
        list = l
        self.pick = pick
        super.init(frame: CGRect(x: 0, y: 0, width: CGFloat(l.count + 1) * 34 + 16, height: 36))
        wantsLayer = true
        for (i, e) in l.enumerated() { guard let u = e.picture() else { continue }; let x = ImageLayer(); x.frame = cell(i).insetBy(dx: 5, dy: 5); x.contentsGravity = .resizeAspect; layer!.addSublayer(x); x.show(u, pixels: 48) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }
    private func cell(_ i: Int) -> CGRect { CGRect(x: 8 + CGFloat(i) * 34, y: 1, width: 34, height: 34) }
    override func draw(_ d: NSRect) {
        for i in 0...list.count {
            if i == hover { Theme.strongFill.setFill(); NSBezierPath(ovalIn: cell(i)).fill() }
            if i == list.count { Theme.draw(symbol: "face.smiling.inverse", in: cell(i), size: 15, color: Theme.secondary) } else if list[i].picture() == nil { list[i].name.draw(in: cell(i).insetBy(dx: 0, dy: 3), .systemFont(ofSize: 20), Theme.text, align: .center) }
        }
    }
    private func index(_ e: NSEvent) -> Int { let p = convert(e.locationInWindow, from: nil); return (0...list.count).first { cell($0).contains(p) } ?? -1 }
    override func mouseMoved(with e: NSEvent) { hover = index(e); needsDisplay = true }
    override func mouseExited(with e: NSEvent) { hover = -1; needsDisplay = true }
    override func mouseUp(with e: NSEvent) { let i = index(e); enclosingMenuItem?.menu?.cancelTracking(); if i >= 0 { pick(i < list.count ? list[i] : nil) } }
}

enum ReactionList {
    static func show(_ m: Message, _ e: Emoji) {
        API.shared.get("/channels/\(m.channelID)/messages/\(m.id)/reactions/\(API.escape(e.apiName))", ["limit": "100"]) { r in
            guard r.ok else { Alert.show("Couldn't load the reactions", r.problem); return }
            let s = Store.shared, g = s.channels[m.channelID]?.guildID ?? 0
            let names = r.json.map { s.name(s.intern($0), in: g) }
            Alert.show("\(e.id == 0 ? e.name : ":\(e.name):") — \(names.count)\(names.count == 100 ? "+" : "")", names.joined(separator: "\n"))
        }
    }
}
