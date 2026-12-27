import AppKit

final class SettingsWindow: NSObject, NSWindowDelegate {
    private static var current: SettingsWindow?
    private let window: NSWindow

    static func show() {
        if current == nil { current = SettingsWindow() }
        current!.window.makeKeyAndOrderFront(nil)
    }

    private override init() {
        let tabs = NSTabViewController()
        tabs.tabStyle = .toolbar
        for (t, i, make) in [("Account", "person.crop.circle", AccountPane.init as () -> Pane), ("General", "gearshape", GeneralPane.init), ("Notifications", "bell.badge", NotificationPane.init), ("Voice", "waveform", VoicePane.init), ("Memory", "memorychip", MemoryPane.init)] {
            let v = make()
            v.title = t
            let item = NSTabViewItem(viewController: v)
            item.label = t
            item.image = NSImage(systemSymbolName: i, accessibilityDescription: t)
            tabs.addTabViewItem(item)
        }
        window = NSWindow(contentViewController: tabs)
        super.init()
        window.styleMask = [.titled, .closable]
        window.toolbarStyle = .preference
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
    }
    func windowWillClose(_ n: Notification) { DispatchQueue.main.async { SettingsWindow.current = nil; Memory.trim() } }
}

class Pane: NSViewController {
    let grid = NSGridView()
    private var targets: [Target] = []
    final class Target: NSObject { let f: (Any) -> Void; init(_ f: @escaping (Any) -> Void) { self.f = f }; @objc func fire(_ s: Any) { f(s) } }

    init() { super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        view = NSView()
        grid.rowSpacing = 12
        grid.columnSpacing = 12
        view.pin(grid, NSEdgeInsets(top: 24, left: 30, bottom: 24, right: 30))
        view.widthAnchor.constraint(equalToConstant: 540).isActive = true
        build()
        if grid.numberOfColumns > 1 { grid.column(at: 0).xPlacement = .trailing; grid.column(at: 0).width = 150; grid.rowAlignment = .firstBaseline }
        preferredContentSize = view.fittingSize
    }
    func build() {}

    func on(_ c: NSControl, _ f: @escaping (Any) -> Void) { let t = Target(f); targets.append(t); c.target = t; c.action = #selector(Target.fire) }
    func row(_ name: String, _ v: NSView) { grid.addRow(with: [NSTextField(labelWithString: name), v]) }
    func check(_ name: String, _ title: String, _ on: Bool, _ f: @escaping (Bool) -> Void) {
        let b = NSButton(checkboxWithTitle: title, target: nil, action: nil)
        b.state = on ? .on : .off
        self.on(b) { f(($0 as! NSButton).state == .on) }
        row(name, b)
    }
    func popup(_ name: String, _ items: [String], _ selected: Int, _ f: @escaping (Int) -> Void) {
        let p = NSPopUpButton()
        p.addItems(withTitles: items)
        p.selectItem(at: selected)
        on(p) { f(($0 as! NSPopUpButton).indexOfSelectedItem) }
        row(name, p)
    }
    func note(_ s: String) {
        let l = NSTextField(wrappingLabelWithString: s)
        l.font = .systemFont(ofSize: 11)
        l.textColor = Theme.secondary
        l.preferredMaxLayoutWidth = 310
        row("", l)
    }
}

private final class AccountPane: Pane {
    private var name: NSTextField!, pronouns: NSTextField!
    private let bio = NSTextView(frame: CGRect(x: 0, y: 0, width: 300, height: 80))

    override func build() {
        guard let me = Store.shared.me, Store.shared.isReady else { row("", NSTextField(labelWithString: "You're not signed in.")); return }
        let avatar = AvatarView(size: 64)
        avatar.show(me, pixels: 160)
        let change = NSButton(title: "Change Picture…", target: nil, action: nil)
        on(change) { [weak self] _ in self?.picture(avatar) }
        row("", NSStackView(views: [avatar, change]))
        row("Username", NSTextField(labelWithString: me.tag))
        name = NSTextField(string: me.globalName ?? "")
        pronouns = NSTextField(string: "")
        for f in [name!, pronouns!] { f.widthAnchor.constraint(equalToConstant: 300).isActive = true }
        row("Display name", name)
        row("Pronouns", pronouns)
        bio.font = .systemFont(ofSize: 13)
        bio.isRichText = false
        let s = NSScrollView()
        s.documentView = bio
        s.borderType = .bezelBorder
        s.widthAnchor.constraint(equalToConstant: 300).isActive = true
        s.heightAnchor.constraint(equalToConstant: 80).isActive = true
        row("About me", s)
        API.shared.get("/users/\(me.id)/profile") { [weak self] r in
            self?.pronouns.stringValue = r.json["user_profile"]["pronouns"].text
            self?.bio.string = r.json["user_profile"]["bio"].text
        }
        let save = NSButton(title: "Save", target: nil, action: nil)
        on(save) { [weak self] _ in self?.save() }
        let out = NSButton(title: "Log Out…", target: nil, action: nil)
        out.hasDestructiveAction = true
        on(out) { _ in Alert.confirm("Log out of Macord?", "Drafts and unsent messages are lost.", "Log Out") { Store.shared.logOut(revoke: true) } }
        row("", NSStackView(views: [save, out]))
        note("Email, password, two-factor and billing are on discord.com.")
    }

    private func save() {
        let n = name.stringValue
        API.shared.patch("/users/@me", ["global_name": n.isEmpty ? NSNull() : n as Any]) { r in if !r.ok { Alert.show("Couldn't save your name", r.problem) } }
        API.shared.patch("/users/@me/profile", ["bio": bio.string, "pronouns": pronouns.stringValue]) { r in Alert.show(r.ok ? "Saved" : "Couldn't save your profile", r.ok ? "" : r.problem) }
    }

    private func picture(_ avatar: AvatarView) {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.png, .jpeg, .gif, .webP, .heic]
        guard p.runModal() == .OK, let u = p.url, let src = CGImageSourceCreateWithURL(u as CFURL, nil) else { return }
        var data = try? Data(contentsOf: u), type = "image/gif"
        if u.pathExtension.lowercased() != "gif" {
            let o = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 1024, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary
            data = CGImageSourceCreateThumbnailAtIndex(src, 0, o).flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
            type = "image/png"
        }
        guard let data else { return }
        API.shared.patch("/users/@me", ["avatar": "data:\(type);base64,\(data.base64EncodedString())"]) { r in
            guard r.ok else { Alert.show("Couldn't change your picture", r.problem); return }
            Store.shared.intern(r.json)
            avatar.show(Store.shared.me, pixels: 160)
            Store.shared.emit(.me)
        }
    }
}

private final class GeneralPane: Pane {
    override func build() {
        let d = UserDefaults.standard
        let sizes = [12, 13, 14, 15, 16, 18, 20]
        popup("Text size", sizes.map { "\($0) pt" }, sizes.firstIndex(of: Int(Theme.fontSize)) ?? 2) { i in
            d.set(Double(sizes[i]), forKey: "fontSize")
            Theme.fontSize = CGFloat(sizes[i])
            Navigator.shared?.chat.reload()
        }
        popup("Appearance", ["Match macOS", "Light", "Dark"], d.integer(forKey: "appearance")) { d.set($0, forKey: "appearance"); AppDelegate.applyAppearance() }
        check("Pictures", "Play GIFs and animated emoji", Animator.enabled) { d.set($0, forKey: "animate"); Navigator.shared?.chat.reload() }
        popup("Emoji", ["Twemoji, as on Discord", "Apple"], Twemoji.enabled ? 0 : 1) { d.set($0 == 0, forKey: "twemoji"); Twemoji.enabled = $0 == 0; Navigator.shared?.chat.reload() }
        check("Typing", "Check spelling", d.object(forKey: "spelling") as? Bool ?? true) { d.set($0, forKey: "spelling"); Navigator.shared?.chat.composer.text.isContinuousSpellCheckingEnabled = $0 }
        check("", "Show others when I'm typing", d.object(forKey: "sendTyping") as? Bool ?? true) { d.set($0, forKey: "sendTyping") }
        check("Window", "Keep running when the window is closed", d.object(forKey: "background") as? Bool ?? true) { d.set($0, forKey: "background") }
        check("Startup", "Open Macord when I log in", LaunchAtLogin.enabled) { LaunchAtLogin.enabled = $0 }
    }
}

private final class NotificationPane: Pane {
    override func build() {
        check("Notifications", "Show notifications", Notifier.enabled) { Notifier.enabled = $0 }
        check("", "Play a sound", Notifier.sound) { Notifier.sound = $0 }
        check("", "Show what the message says", Notifier.preview) { Notifier.preview = $0 }
        note("Mute servers and channels, or choose what they notify you about, by right-clicking them. Macord uses the same settings as your other Discord apps.")
    }
}

private final class VoicePane: Pane {
    override func build() {
        let v = Voice.shared
        let ins = AudioDevices.list(input: true), outs = AudioDevices.list(input: false)
        popup("Microphone", ["System default"] + ins.map(\.name), (ins.firstIndex { $0.uid == v.inputDevice } ?? -1) + 1) { v.inputDevice = $0 == 0 ? nil : ins[$0 - 1].uid }
        popup("Speakers", ["System default"] + outs.map(\.name), (outs.firstIndex { $0.uid == v.outputDevice } ?? -1) + 1) { v.outputDevice = $0 == 0 ? nil : outs[$0 - 1].uid }
        let s = NSSlider(value: Double(v.sensitivity), minValue: -70, maxValue: -10, target: nil, action: nil)
        s.widthAnchor.constraint(equalToConstant: 220).isActive = true
        on(s) { v.sensitivity = ($0 as! NSSlider).floatValue }
        row("Sends sound above", s)
        check("Processing", "Remove echo and background noise", v.processing) { v.processing = $0 }
        note("Changes to devices and processing apply the next time you join.")
    }
}

private final class MemoryPane: Pane {
    private var timer: Timer?
    override func build() {
        let now = NSTextField(labelWithString: "")
        let show = { now.stringValue = ByteCountFormatter.string(fromByteCount: Int64(Memory.footprint), countStyle: .memory) }
        show()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] t in if self == nil { t.invalidate() } else { show() } }
        row("Memory in use", now)
        let free = NSButton(title: "Free Unused Memory", target: nil, action: nil)
        on(free) { _ in Navigator.shared?.releaseMemory(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: show) }
        row("", free)
        let clear = NSButton(title: "Delete Downloaded Pictures", target: nil, action: nil)
        on(clear) { _ in ImageLoader.shared.clearDisk() }
        row("On disk", clear)
        note("Macord does this by itself in the background. Pictures on disk are capped at 200 MB.")
    }
    override func viewDidDisappear() { timer?.invalidate() }
}
