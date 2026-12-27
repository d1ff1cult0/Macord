import AppKit
import UniformTypeIdentifiers

protocol ComposerDelegate: AnyObject {
    func composerResized()
    func composerEditLast()
    func composerCancelled()
}

final class ComposerTextView: NSTextView {
    var onKey: ((NSEvent) -> Bool)?
    var onFiles: (([URL]) -> Void)?
    var placeholder = "" { didSet { needsDisplay = true } }

    override func keyDown(with e: NSEvent) { if hasMarkedText() || !(onKey?(e) ?? false) { super.keyDown(with: e) } }

    override func draw(_ r: NSRect) {
        super.draw(r)
        guard string.isEmpty, !hasMarkedText() else { return }
        placeholder.draw(in: CGRect(x: textContainerInset.width + 5, y: textContainerInset.height, width: bounds.width - 12, height: 22), font ?? Theme.font(), .placeholderTextColor)
    }

    override func paste(_ sender: Any?) { if !take(.general) { pasteAsPlainText(sender) } }

    private func take(_ p: NSPasteboard) -> Bool {
        if let urls = p.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty { onFiles?(urls); return true }
        guard p.string(forType: .string) == nil, let d = p.data(forType: .png) ?? p.data(forType: .tiff).flatMap({ NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }) else { return false }
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("Pasted image \(Int(Date().timeIntervalSince1970)).png")
        guard (try? d.write(to: f)) != nil else { return false }
        onFiles?([f])
        return true
    }

    override func performDragOperation(_ s: NSDraggingInfo) -> Bool { take(s.draggingPasteboard) || super.performDragOperation(s) }
    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [.fileURL, .string, .png, .tiff] }
}

/// The message field with everything attached to it.
final class Composer: NSView, NSTextViewDelegate {
    weak var delegate: ComposerDelegate?
    private(set) var channel: Channel?
    private let glass = NSGlassEffectView()
    private let body = NSView()
    private let scroll = NSScrollView()
    let text = ComposerTextView(usingTextLayoutManager: false)
    private let bar = NSTextField(labelWithString: "")
    private let barClose: IconButton
    /// Only there while replying. The first checkbox in an app costs almost a megabyte.
    private lazy var ping: NSButton = {
        let b = NSButton(checkboxWithTitle: "Ping", target: nil, action: nil)
        b.controlSize = .small
        b.state = .on
        b.toolTip = "Notify the person you're replying to"
        body.addSubview(b)
        needsLayout = true
        hasPing = true
        return b
    }()
    private var hasPing = false
    private let tray = NSStackView()
    private let status = NSTextField(labelWithString: "")
    private var buttons = NSStackView()
    private var sendButton: IconButton!
    private var micButton: IconButton!
    private(set) var reply: Message?
    private(set) var editing: Message?
    private var uploads: [Actions.Upload] = []
    private var lastTyping = Date.distantPast
    private var cooldown = Date.distantPast
    private var cooldownTimer: Timer?
    private var typists = ""
    private static var drafts: [Snowflake: NSAttributedString] = [:]
    private lazy var completer = Completer(self)
    private var recorder: VoiceRecorder?

    override init(frame: NSRect) {
        var closeBar: () -> Void = {}
        barClose = IconButton("xmark.circle.fill", "Cancel", size: 13) { closeBar() }
        super.init(frame: frame)
        closeBar = { [weak self] in self?.cancelModes() }

        text.isRichText = false
        text.allowsUndo = true
        text.drawsBackground = false
        text.font = Theme.font()
        text.textColor = Theme.text
        text.textContainerInset = CGSize(width: 0, height: 5)
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isContinuousSpellCheckingEnabled = UserDefaults.standard.object(forKey: "spelling") as? Bool ?? true
        text.delegate = self
        // These load language models into the app.
        text.writingToolsBehavior = .none
        text.inlinePredictionType = .no
        text.setAccessibilityLabel("Message")
        text.onKey = { [weak self] in self?.key($0) ?? false }
        text.onFiles = { [weak self] in self?.attach($0) }
        text.registerForDraggedTypes([.fileURL, .png, .tiff])
        scroll.documentView = text
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.verticalScrollElasticity = .none

        let plus = IconButton("plus", "Attach a file or make a poll", size: 16) { [weak self] in self?.plusMenu() }
        let gif = IconButton("sparkles.rectangle.stack", "GIFs and stickers", size: 15) { [weak self] in self?.picker(.gifs) }
        let emoji = IconButton("face.smiling", "Emoji", size: 16) { [weak self] in self?.picker(.emoji) }
        micButton = IconButton("mic", "Record a voice message", size: 15) { [weak self] in self?.record() }
        sendButton = IconButton("arrow.up.circle.fill", "Send", size: 22) { [weak self] in self?.send() }
        sendButton.contentTintColor = .controlAccentColor
        sendButton.isHidden = true
        buttons = NSStackView(views: [gif, emoji, micButton, sendButton])
        buttons.spacing = 2
        for b in [gif, emoji, micButton!, sendButton!] { b.widthAnchor.constraint(equalToConstant: 30).isActive = true; b.heightAnchor.constraint(equalToConstant: 30).isActive = true }
        self.plus = plus

        bar.font = Theme.font(-2, .medium)
        bar.textColor = Theme.secondary
        bar.lineBreakMode = .byTruncatingTail
        tray.spacing = 8
        tray.alignment = .centerY
        for v in [bar, barClose, tray, plus, scroll, buttons] { body.addSubview(v) }
        glass.contentView = body
        glass.cornerRadius = 21
        addSubview(glass)
        status.font = Theme.font(-3)
        status.textColor = Theme.secondary
        status.lineBreakMode = .byTruncatingTail
        addSubview(status)
        refreshModes()
    }
    required init?(coder: NSCoder) { fatalError() }
    private var plus: IconButton!
    override var isFlipped: Bool { true }

    // MARK: Layout

    private var hasBar: Bool { reply != nil || editing != nil || recorder != nil }

    var fittingHeight: CGFloat {
        let used = text.layoutManager.map { lm -> CGFloat in lm.ensureLayout(for: text.textContainer!); return lm.usedRect(for: text.textContainer!).height } ?? 18
        return min(max(ceil(used), 18) + 24, 260) + (hasBar ? 28 : 0) + (uploads.isEmpty ? 0 : 84) + 18
    }

    override func layout() {
        super.layout()
        let h = bounds.height - 18
        glass.frame = CGRect(x: 0, y: 0, width: bounds.width, height: h)
        body.frame = glass.bounds
        status.frame = CGRect(x: 16, y: h + 2, width: bounds.width - 32, height: 14)
        // The glass content isn't flipped, so measure from the bottom.
        let input = h - (hasBar ? 28 : 0) - (uploads.isEmpty ? 0 : 84)
        plus.frame = CGRect(x: 7, y: 6, width: 30, height: 30)
        let w = CGFloat(buttons.arrangedSubviews.filter { !$0.isHidden }.count) * 32
        buttons.frame = CGRect(x: bounds.width - w - 7, y: 6, width: w, height: 30)
        scroll.frame = CGRect(x: 40, y: 7, width: bounds.width - w - 54, height: input - 14)
        text.minSize = CGSize(width: 0, height: scroll.frame.height)
        text.frame.size.width = scroll.frame.width
        bar.frame = CGRect(x: 18, y: h - 25, width: bounds.width - (reply == nil ? 60 : 120), height: 17)
        barClose.frame = CGRect(x: bounds.width - 34, y: h - 27, width: 22, height: 22)
        if hasPing { ping.frame = CGRect(x: bounds.width - 92, y: h - 26, width: 56, height: 20) }
        tray.frame = CGRect(x: 16, y: input - 4, width: bounds.width - 32, height: 78)
    }

    private func resized() { delegate?.composerResized() }

    // MARK: State

    func open(_ c: Channel?) {
        if let old = channel { Composer.drafts[old.id] = text.string.isEmpty || editing != nil ? nil : NSAttributedString(attributedString: text.attributedString()) }
        completer.close()
        recorder?.cancel(); recorder = nil
        channel = c
        reply = nil; editing = nil; uploads = []
        rebuildTray()
        text.undoManager?.removeAllActions()
        text.textStorage?.setAttributedString(c.flatMap { Composer.drafts[$0.id] } ?? NSAttributedString())
        text.font = Theme.font()
        update()
        refreshModes()
        cooldown = .distantPast
        tick()
    }

    /// Whether the user may write here, and the hint that says so.
    func update() {
        guard let c = channel else { return }
        let s = Store.shared
        let can = s.canSend(in: c)
        text.isEditable = can
        text.placeholder = can ? (c.type.isPrivate ? "Message \(s.title(c))" : "Message #\(s.title(c))") : c.thread?.locked ?? false ? "This thread is locked" : "You can't send messages here"
        plus.isEnabled = can && s.can(Permission.attach, in: c)
        buttons.isHidden = !can
        micButton.isEnabled = c.guildID == 0 || s.can(Permission.voiceMessages, in: c)
        changed()
    }

    func focus() { window?.makeFirstResponder(text) }

    func begin(reply m: Message) { editing = nil; reply = m; ping.state = m.author.id == Store.shared.me.id ? .off : .on; refreshModes(); focus() }

    func begin(editing m: Message) {
        reply = nil
        editing = m
        text.string = m.content
        text.font = Theme.font()
        refreshModes()
        focus()
        text.setSelectedRange(NSRange(location: text.string.utf16.count, length: 0))
    }

    func cancelModes() {
        if recorder != nil { recorder?.cancel(); recorder = nil }
        if editing != nil { text.string = "" }
        reply = nil; editing = nil
        refreshModes()
        delegate?.composerCancelled()
    }

    private func refreshModes() {
        let s = Store.shared
        if recorder != nil { bar.stringValue = "Recording… press send when you're done" } else if let r = reply { bar.stringValue = "Replying to \(s.name(r.author, in: channel?.guildID ?? 0))" } else if editing != nil { bar.stringValue = "Editing your message" }
        bar.isHidden = !hasBar
        barClose.isHidden = !hasBar
        if hasPing || reply != nil { ping.isHidden = reply == nil }
        changed()
        needsLayout = true
        resized()
    }

    private func changed() {
        let empty = text.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && uploads.isEmpty && recorder == nil
        if sendButton.isHidden != empty { sendButton.isHidden = empty; micButton.isHidden = !empty; needsLayout = true }
    }

    func textDidChange(_ n: Notification) {
        changed()
        resized()
        completer.update()
        if editing == nil, !text.string.isEmpty, !text.string.hasPrefix("/"), Date().timeIntervalSince(lastTyping) > 8, let c = channel { lastTyping = Date(); Actions.typing(c) }
    }

    func textViewDidChangeSelection(_ n: Notification) { completer.update() }

    /// New text must not inherit the look of a mention it follows.
    func textView(_ v: NSTextView, shouldChangeTypingAttributes old: [String: Any], toAttributes new: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] { [.font: Theme.font(), .foregroundColor: Theme.text] }

    // MARK: Keys

    private func key(_ e: NSEvent) -> Bool {
        let shift = e.modifierFlags.contains(.shift)
        if completer.isOpen, completer.key(e) { return true }
        switch e.keyCode {
        case 36, 76:
            if shift || e.modifierFlags.contains(.option) { text.insertNewlineIgnoringFieldEditor(nil); return true }
            // Enter inside an open code block adds a line.
            if text.string.components(separatedBy: "```").count % 2 == 0 { text.insertNewlineIgnoringFieldEditor(nil); return true }
            send()
            return true
        case 126 where text.string.isEmpty && editing == nil: delegate?.composerEditLast(); return true
        case 53:
            if hasBar { cancelModes() } else { delegate?.composerCancelled() }
            return true
        default: break
        }
        if e.modifierFlags.contains(.command), !shift, let k = e.charactersIgnoringModifiers, let mark = ["b": "**", "i": "*", "u": "__"][k] { wrap(mark); return true }
        return false
    }

    private func wrap(_ mark: String) {
        let r = text.selectedRange()
        let s = (text.string as NSString).substring(with: r)
        text.insertText(mark + s + mark, replacementRange: r)
        text.setSelectedRange(NSRange(location: r.location + mark.utf16.count, length: r.length))
    }

    // MARK: Sending

    /// Turns displayed mentions and emoji back into markup.
    private var outgoing: String {
        let a = text.attributedString()
        var out = ""
        a.enumerateAttribute(.markup, in: NSRange(location: 0, length: a.length)) { v, r, _ in
            let shown = (a.string as NSString).substring(with: r)
            // An edited mention is just text again.
            if let m = v as? NSArray, m.count == 2, m[1] as? String == shown { out += m[0] as! String } else { out += shown }
        }
        // :name: for custom emoji in this server.
        if let g = channel.flatMap({ Store.shared.guilds[$0.guildID] }), out.contains(":") {
            for e in g.emojis where e.available && (!e.animated || Store.shared.premium > 0) { out = out.replacingOccurrences(of: "(?<![<:\\w]|<a)(:\(e.name):)(?!\\d)", with: e.markup, options: .regularExpression) }
        }
        for m in Set(out.matches(of: #/:([a-z0-9_+\-]+):/#).map { String($0.1) }) { if let e = EmojiCatalog.aliases[m] { out = out.replacingOccurrences(of: ":\(m):", with: e) } }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func send() {
        guard let c = channel, Store.shared.canSend(in: c) else { return }
        if let r = recorder {
            recorder = nil
            refreshModes()
            r.finish { file, seconds, wave in
                guard let file else { return }
                Actions.upload([.init(file: file, name: "voice-message.ogg")], channel: c.id, progress: { _ in }) { list, problem in
                    guard var a = list?.first else { Alert.show("Couldn't send the voice message", problem); return }
                    a["duration_secs"] = seconds
                    a["waveform"] = wave
                    API.shared.post("/channels/\(c.id)/messages", ["content": "", "flags": 1 << 13, "attachments": [a], "nonce": String(Snowflake.nonce())] as [String: Any]) { if !$0.ok { Alert.show("Couldn't send the voice message", $0.problem) } }
                }
            }
            return
        }
        let s = outgoing
        if let m = editing {
            if s.isEmpty { Alert.confirm("Delete this message?", "You removed all of its text.", "Delete") { Actions.delete(m) } } else if s != m.content { Actions.edit(m, s) }
            cancelModes()
            return
        }
        guard !s.isEmpty || !uploads.isEmpty else { return }
        guard s.count <= (Store.shared.premium == 2 ? 4000 : 2000) else { Alert.show("That message is too long", "Discord allows \(Store.shared.premium == 2 ? 4000 : 2000) characters; this has \(s.count)."); return }
        guard cooldown < Date() else { NSSound.beep(); return }
        if s.hasPrefix("/"), let done = Commands.run(s, in: c) { if done { clear() }; return }
        Actions.send(s, to: c, reply: reply, ping: reply != nil && ping.state == .on, uploads: uploads)
        if c.slowmode > 0, !Store.shared.can(Permission.manageMessages, in: c) { cooldown = Date().addingTimeInterval(Double(c.slowmode)); tick() }
        clear()
    }

    private func clear() {
        text.string = ""
        uploads = []
        reply = nil
        completer.close()
        rebuildTray()
        lastTyping = .distantPast
        if let c = channel { Composer.drafts[c.id] = nil }
        refreshModes()
    }

    // MARK: Status line

    func show(typing: String) { typists = typing; tick() }

    private func tick() {
        cooldownTimer?.invalidate()
        cooldownTimer = nil
        let left = cooldown.timeIntervalSinceNow
        if left > 0 {
            status.stringValue = "Slow mode: \(Theme.duration(left)) left"
            cooldownTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: false) { [weak self] _ in self?.tick() }
        } else { status.stringValue = typists.isEmpty && (channel?.slowmode ?? 0) > 0 ? "Slow mode is on (\(Theme.duration(Double(channel!.slowmode))))" : typists }
    }

    // MARK: Attachments

    func attach(_ files: [URL]) {
        guard let c = channel, Store.shared.canSend(in: c), Store.shared.can(Permission.attach, in: c), editing == nil else { NSSound.beep(); return }
        for f in files.prefix(10 - uploads.count) {
            if (try? f.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false { Alert.show("Folders can't be sent", "Compress “\(f.lastPathComponent)” first."); continue }
            uploads.append(.init(file: f, name: f.lastPathComponent))
        }
        rebuildTray()
        changed()
        resized()
        focus()
    }

    private func rebuildTray() {
        tray.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (i, u) in uploads.enumerated() {
            let v = UploadChip(u, remove: { [weak self] in self?.uploads.remove(at: i); self?.rebuildTray(); self?.changed(); self?.resized() }) { [weak self] in self?.uploads[i] = $0; self?.rebuildTray() }
            tray.addArrangedSubview(v)
        }
        tray.addArrangedSubview(NSView())
        tray.isHidden = uploads.isEmpty
        needsLayout = true
    }

    private func plusMenu() {
        let c = channel
        guard let c else { return }
        let s = Store.shared
        var items: [NSMenuItem?] = [MenuItem("Upload a File…", "paperclip") { [weak self] in self?.browse() }]
        if s.can(Permission.polls, in: c) || c.guildID == 0 { items.append(MenuItem("Create a Poll…", "chart.bar") { [weak self] in PollEditor.present(for: c, in: self?.window) }) }
        if c.guildID != 0, !c.type.isThread, !c.type.isVoice, s.can(Permission.publicThreads, in: c) {
            items.append(MenuItem("Start a Thread…", "bubble.left.and.bubble.right") {
                Alert.ask("Start a thread", placeholder: "Thread name", button: "Create") { name in if !name.isEmpty { Actions.startThread(c, from: nil, name: name) { Navigator.shared?.open($0) } } }
            })
        }
        let m = NSMenu.of(items)
        m.popUp(positioning: nil, at: CGPoint(x: 0, y: plus.bounds.height + 6), in: plus)
    }

    func browse() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.canChooseDirectories = false
        guard let w = window else { return }
        p.beginSheetModal(for: w) { [weak self] r in if r == .OK { self?.attach(p.urls) } }
    }

    private func picker(_ tab: Picker.Tab) {
        guard let c = channel else { return }
        let anchor: NSView = buttons.arrangedSubviews[tab == .emoji ? 1 : 0]
        Picker.show(tab, for: c, from: anchor) { [weak self] pick in
            guard let self else { return }
            switch pick {
            case .emoji(let e): self.insert(e)
            case .gif(let url): Actions.send(url, to: c, reply: self.reply); self.cancelModes()
            case .sticker(let s): Actions.send("", to: c, reply: self.reply, stickers: [s]); self.cancelModes()
            }
        }
    }

    private func record() {
        VoiceRecorder.start { [weak self] r in self?.recorder = r; self?.refreshModes() }
    }

    // MARK: Inserting

    func insert(_ e: Emoji) { insert(e.id == 0 ? e.name : ":\(e.name):", markup: e.id == 0 ? nil : e.markup, replacing: text.selectedRange()) }

    func insert(_ shown: String, markup: String?, replacing r: NSRange) {
        let a = NSMutableAttributedString(string: shown, attributes: [.font: Theme.font(), .foregroundColor: Theme.text])
        if let markup { a.addAttributes([.markup: [markup, shown] as NSArray, .foregroundColor: NSColor.controlAccentColor, .font: Theme.font(0, .medium)], range: NSRange(location: 0, length: a.length)) }
        if markup != nil || shown.count <= 2 { a.append(NSAttributedString(string: " ", attributes: [.font: Theme.font(), .foregroundColor: Theme.text])) }
        guard text.shouldChangeText(in: r, replacementString: a.string) else { return }
        text.textStorage?.replaceCharacters(in: r, with: a)
        text.didChangeText()
        text.setSelectedRange(NSRange(location: r.location + a.length, length: 0))
        focus()
    }

    func type(_ e: NSEvent) { guard text.isEditable else { return }; focus(); text.keyDown(with: e) }
}

/// A file waiting to be sent.
private final class UploadChip: NSView {
    init(_ u: Actions.Upload, remove: @escaping () -> Void, change: @escaping (Actions.Upload) -> Void) {
        super.init(frame: .zero)
        wantsLayer = true
        layer!.cornerRadius = 12
        layer!.backgroundColor = Theme.fill.cgColor
        let image = NSImageView()
        image.imageScaling = .scaleProportionallyUpOrDown
        image.wantsLayer = true
        image.layer!.cornerRadius = 6
        image.layer!.masksToBounds = true
        let o = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 112] as CFDictionary
        if let s = CGImageSourceCreateWithURL(u.file as CFURL, nil), let t = CGImageSourceCreateThumbnailAtIndex(s, 0, o) { image.image = NSImage(cgImage: t, size: .zero) } else { image.image = NSWorkspace.shared.icon(forFile: u.file.path) }
        image.alphaValue = u.spoiler ? 0.35 : 1
        let name = NSTextField(labelWithString: u.name)
        name.font = Theme.font(-3)
        name.lineBreakMode = .byTruncatingMiddle
        name.alignment = .center
        let x = IconButton("xmark.circle.fill", "Remove", size: 13, remove)
        let eye = IconButton(u.spoiler ? "eye.slash.fill" : "eye", u.spoiler ? "Marked as spoiler" : "Mark as spoiler", size: 11) { var n = u; n.spoiler.toggle(); change(n) }
        let pen = IconButton("text.below.photo", "Rename or describe", size: 11) { Alert.ask("Describe this file", "Screen readers read this out.", placeholder: "Description", value: u.about, button: "Save") { var n = u; n.about = $0; change(n) } }
        for v in [image, name, x, eye, pen] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 108), heightAnchor.constraint(equalToConstant: 76),
            image.topAnchor.constraint(equalTo: topAnchor, constant: 6), image.centerXAnchor.constraint(equalTo: centerXAnchor), image.widthAnchor.constraint(equalToConstant: 56), image.heightAnchor.constraint(equalToConstant: 46),
            name.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6), name.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6), name.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
            x.topAnchor.constraint(equalTo: topAnchor, constant: 3), x.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -3),
            eye.topAnchor.constraint(equalTo: x.bottomAnchor, constant: 4), eye.centerXAnchor.constraint(equalTo: x.centerXAnchor),
            pen.topAnchor.constraint(equalTo: topAnchor, constant: 4), pen.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 5),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
}

/// The list that appears while typing @, #, : or /.
final class Completer: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    struct Suggestion { var title: String; var detail: String = ""; var picture: String?; var glyph: String = ""; var symbol: String?; var insert: String; var markup: String?; var color: NSColor? = nil }

    private unowned let composer: Composer
    private let panel = NSGlassEffectView()
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private var items: [Suggestion] = []
    private var range = NSRange()
    private var dismissed = false
    private(set) var isOpen = false
    private var lastSearch = ""

    init(_ c: Composer) {
        composer = c
        super.init()
        table.addTableColumn(NSTableColumn(identifier: .init("c")))
        table.headerView = nil
        table.backgroundColor = .clear
        table.rowHeight = 32
        table.intercellSpacing = .zero
        table.style = .inset
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        table.refusesFirstResponder = true
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        panel.contentView = scroll
        panel.cornerRadius = 18
        Store.shared.observe(self) { [weak self] change in if case .members = change, let self, self.isOpen, self.lastSearch.hasPrefix("@") { self.update() } }
    }

    func close() { isOpen = false; panel.removeFromSuperview(); items = [] }

    /// Looks at the word before the caret.
    func update() {
        let t = composer.text
        let caret = t.selectedRange()
        guard let c = composer.channel, caret.length == 0, t.isEditable else { close(); return }
        let s = t.string as NSString
        var start = caret.location
        while start > 0, caret.location - start < 40 {
            let u = s.character(at: start - 1)
            if u == 10 || (u == 32 && !(s.length > 0 && s.character(at: 0) == 47 && start <= caret.location)) { break }
            if u == 32 { break }
            start -= 1
        }
        let word = s.substring(with: NSRange(location: start, length: caret.location - start))
        if caret.location > 0, start < s.length, t.attributedString().attribute(.markup, at: max(0, caret.location - 1), effectiveRange: nil) != nil { close(); return }
        guard let first = word.first, "@#:/".contains(first) else { dismissed = false; close(); return }
        if dismissed { return }
        range = NSRange(location: start, length: caret.location - start)
        let q = String(word.dropFirst()).lowercased()
        switch first {
        case "@": items = people(q, c)
        case "#": items = channels(q, c)
        case ":": items = q.count >= 2 && !q.hasSuffix(":") ? emoji(q, c) : []
        default: items = start == 0 ? Commands.suggestions(q, in: c) { [weak self] in self?.update() } : []
        }
        lastSearch = word
        guard !items.isEmpty, let host = composer.superview else { close(); return }
        isOpen = true
        if panel.superview !== host { host.addSubview(panel) }
        let h = min(CGFloat(items.count) * 32 + 20, 280)
        let f = composer.frame
        let y = host.isFlipped ? f.minY - h - 8 : f.maxY + 8
        panel.frame = CGRect(x: f.minX, y: y, width: min(f.width, 460), height: h)
        table.reloadData()
        table.selectRowIndexes([0], byExtendingSelection: false)
        table.scrollRowToVisible(0)
    }

    private func people(_ q: String, _ c: Channel) -> [Suggestion] {
        let store = Store.shared
        var out: [(Int, Suggestion)] = []
        func rank(_ names: [String]) -> Int? {
            if q.isEmpty { return 2 }
            let l = names.map { $0.lowercased() }
            return l.contains { $0.hasPrefix(q) } ? 0 : l.contains { $0.contains(q) } ? 1 : nil
        }
        func add(_ u: User) {
            let n = store.name(u, in: c.guildID)
            if let r = rank([n, u.username, u.name]) { out.append((r, .init(title: n, detail: u.tag, picture: CDN.avatar(u, member: store.guilds[c.guildID]?.members[u.id], guild: c.guildID), glyph: String(n.prefix(1)), insert: "@" + n, markup: "<@\(u.id)>"))) }
        }
        if let g = store.guilds[c.guildID] {
            // People who spoke recently come first.
            var seen = Set<Snowflake>()
            for m in store.logs[c.id]?.messages.reversed() ?? [] where !m.author.isWebhook && seen.insert(m.author.id).inserted { add(m.author) }
            for id in g.members.keys where !seen.contains(id) { if let u = store.user(id) { add(u) } }
            if q.count >= 2, lastSearch != "@" + q { store.searchMembers(q, guild: g.id) }
            let everyone = store.can(Permission.everyone, in: c)
            for r in g.roles where r.id != g.id && (r.mentionable || everyone) { if let k = rank([r.name]) { out.append((k + 1, .init(title: "@" + r.name, detail: "Role", symbol: "person.2.fill", insert: "@" + r.name, markup: "<@&\(r.id)>", color: Theme.color(r.color)))) } }
            if everyone { for (n, d) in [("everyone", "Notify the whole server"), ("here", "Notify everyone who's online")] where rank([n]) != nil && !q.isEmpty { out.append((0, .init(title: "@" + n, detail: d, symbol: "megaphone.fill", insert: "@" + n + " ", markup: nil))) } }
        } else { for id in c.recipients { if let u = store.user(id) { add(u) } } }
        return Array(out.enumerated().sorted { ($0.element.0, $0.offset) < ($1.element.0, $1.offset) }.map(\.element.1).prefix(20))
    }

    private func channels(_ q: String, _ c: Channel) -> [Suggestion] {
        guard let g = Store.shared.guilds[c.guildID] else { return [] }
        return (g.channels + g.threads).filter { $0.type != .category && Store.shared.isVisible($0) && (q.isEmpty || $0.name.lowercased().contains(q)) }
            .sorted { ($0.name.lowercased().hasPrefix(q) ? 0 : 1, $0.position) < ($1.name.lowercased().hasPrefix(q) ? 0 : 1, $1.position) }
            .prefix(20).map { .init(title: $0.name, detail: Store.shared.channels[$0.parentID]?.name ?? "", symbol: ChannelIcon.symbol($0), insert: "#" + $0.name, markup: "<#\($0.id)>") }
    }

    private func emoji(_ q: String, _ c: Channel) -> [Suggestion] {
        var out: [Suggestion] = []
        for (_, list) in Picker.customEmoji(for: c) { for e in list where e.name.lowercased().contains(q) { out.append(.init(title: ":\(e.name):", picture: CDN.emoji(e.id), insert: ":\(e.name):", markup: e.markup)) } }
        out.sort { ($0.title.lowercased().hasPrefix(":" + q) ? 0 : 1, $0.title.count) < ($1.title.lowercased().hasPrefix(":" + q) ? 0 : 1, $1.title.count) }
        return Array((EmojiCatalog.search(q, limit: 6).map { .init(title: ":\($0.name):", glyph: $0.emoji, insert: $0.emoji, markup: nil) } + out.prefix(12)).prefix(16))
    }

    func key(_ e: NSEvent) -> Bool {
        switch e.keyCode {
        case 126: move(-1)
        case 125: move(1)
        case 36, 48, 76: accept()
        case 53: dismissed = true; close()
        default: return false
        }
        return true
    }

    private func move(_ d: Int) {
        let n = (table.selectedRow + d + items.count) % items.count
        table.selectRowIndexes([n], byExtendingSelection: false)
        table.scrollRowToVisible(n)
    }

    @objc private func clicked() { if table.clickedRow >= 0 { accept() } }

    private func accept() {
        guard let s = items[safe: table.selectedRow] else { return }
        close()
        composer.insert(s.insert, markup: s.markup, replacing: range)
    }

    func numberOfRows(in t: NSTableView) -> Int { items.count }
    func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row: Int) -> NSView? {
        let v = t.makeView(withIdentifier: SimpleCell.id, owner: nil) as? SimpleCell ?? SimpleCell()
        let s = items[row]
        v.set(title: s.title, detail: s.detail, picture: s.picture, glyph: s.glyph, symbol: s.symbol, size: 22, color: s.color)
        return v
    }
}

/// An icon, a title and a detail on one line. Used by every small list.
final class SimpleCell: NSTableCellView {
    static let id = NSUserInterfaceItemIdentifier("simple")
    private let picture = ImageLayer()
    private var title = "", detail = "", glyph = "", symbol: String?, size: CGFloat = 22, color: NSColor?, hasPicture = false, badge = 0

    init() {
        super.init(frame: .zero)
        identifier = SimpleCell.id
        wantsLayer = true
        layer!.addSublayer(picture)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var backgroundStyle: NSView.BackgroundStyle { didSet { needsDisplay = true } }

    func set(title: String, detail: String = "", picture url: String? = nil, glyph: String = "", symbol: String? = nil, size: CGFloat = 22, color: NSColor? = nil, badge: Int = 0) {
        self.title = title; self.detail = detail; self.glyph = glyph; self.symbol = symbol; self.size = size; self.color = color; self.badge = badge
        hasPicture = url != nil
        picture.show(url, pixels: CDN.avatarPixels)
        picture.cornerRadius = url?.contains("/emojis/") ?? false ? 0 : size / 2
        picture.isHidden = url == nil
        setAccessibilityLabel(title + " " + detail)
        needsLayout = true
        needsDisplay = true
    }

    override func layout() { super.layout(); picture.frame = CGRect(x: 6, y: (bounds.height - size) / 2, width: size, height: size) }

    override func draw(_ r: NSRect) {
        let emphasized = backgroundStyle == .emphasized
        let main = emphasized ? NSColor.alternateSelectedControlTextColor : color ?? Theme.text
        let box = CGRect(x: 6, y: (bounds.height - size) / 2, width: size, height: size)
        if let symbol { Theme.draw(symbol: symbol, in: box, size: size * 0.6, color: emphasized ? main : Theme.secondary) } else if !hasPicture, !glyph.isEmpty {
            if glyph.first!.isEmoji { glyph.draw(in: box.insetBy(dx: -2, dy: 0), .systemFont(ofSize: size * 0.75), main, align: .center) } else {
                Theme.strongFill.setFill()
                NSBezierPath(ovalIn: box).fill()
                glyph.uppercased().draw(in: CGRect(x: box.minX, y: box.midY - size * 0.3, width: size, height: size * 0.6), .systemFont(ofSize: size * 0.45, weight: .semibold), main, align: .center)
            }
        }
        let f = Theme.font(-0.5, .medium), x = size + 16
        var right = bounds.width - 8
        if badge > 0 { right -= Badges.draw(badge, right: right, midY: bounds.midY) + 6 }
        let w = min(ceil(title.size(f).width) + 2, right - x)
        let h = ceil(f.boundingRectForFont.height)
        title.draw(in: CGRect(x: x, y: (bounds.height - h) / 2 + 1, width: w, height: h), f, main)
        if !detail.isEmpty, right - x - w > 30 { detail.draw(in: CGRect(x: x + w + 8, y: (bounds.height - h) / 2 + 2, width: right - x - w - 8, height: h), Theme.font(-2), emphasized ? main.withAlphaComponent(0.8) : Theme.secondary) }
    }
}

enum Badges {
    /// Draws a red count ending at `right` and returns its width.
    @discardableResult static func draw(_ n: Int, right: CGFloat, midY: CGFloat, color: NSColor = Theme.danger) -> CGFloat {
        let s = n > 999 ? "999+" : String(n)
        let f = NSFont.systemFont(ofSize: 11, weight: .bold)
        let w = max(18, ceil(s.size(f).width) + 11)
        color.setFill()
        NSBezierPath(roundedRect: CGRect(x: right - w, y: midY - 9, width: w, height: 18), xRadius: 9, yRadius: 9).fill()
        s.draw(in: CGRect(x: right - w, y: midY - 7, width: w, height: 14), f, .white, align: .center)
        return w
    }
}

enum ChannelIcon {
    static func symbol(_ c: Channel) -> String {
        switch c.type {
        case .voice: "speaker.wave.2"
        case .stage: "dot.radiowaves.left.and.right"
        case .news: "megaphone"
        case .forum: "bubble.left.and.text.bubble.right"
        case .media: "photo.on.rectangle"
        case .thread, .newsThread, .privateThread: "bubble.left.and.bubble.right"
        case .dm: "person"
        case .group: "person.2"
        case .category: "folder"
        default: "number"
        }
    }
}
