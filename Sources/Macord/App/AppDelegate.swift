import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    static let shared = AppDelegate()
    private var pressure: DispatchSourceMemoryPressure?
    private var idle: Timer?

    func applicationDidFinishLaunching(_ n: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        AppDelegate.applyAppearance()
        NSApp.mainMenu = MainMenu.build()
        Notifier.shared.start()
        Voice.shared.start()
        Ringer.shared.start()
        TestConsole.start()
        Store.shared.onLoggedOut = { why in Voice.shared.leave(); Navigator.end(); Notifier.updateBadge(); LoginWindow.show(why) }
        Store.shared.onInteraction = { name, d in
            if name == "INTERACTION_MODAL_CREATE", let c = Navigator.shared?.channel { ModalSheet(d, c).present(in: Navigator.shared?.window) }
            if name == "INTERACTION_FAILURE" { Alert.show("The app didn't respond", "Try again in a moment.") }
        }
        let p = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        p.setEventHandler { Navigator.shared?.releaseMemory() }
        p.resume()
        pressure = p
        if let t = Keychain.token { enter(t) } else { LoginWindow.show() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { ImageLoader.shared.trimDisk() }
    }

    func enter(_ token: String) { Store.shared.logIn(token: token); Navigator.start() }

    static func applyAppearance() { NSApp.appearance = [nil, NSAppearance(named: .aqua), NSAppearance(named: .darkAqua)][safe: UserDefaults.standard.integer(forKey: "appearance")] ?? nil }

    func applicationDidResignActive(_ n: Notification) {
        idle?.invalidate()
        idle = Timer.scheduledTimer(withTimeInterval: 20, repeats: false) { _ in Navigator.shared?.releaseMemory() }
        idle?.tolerance = 10
    }
    func applicationDidBecomeActive(_ n: Notification) { idle?.invalidate(); idle = nil }
    func applicationShouldTerminateAfterLastWindowClosed(_ a: NSApplication) -> Bool { !(UserDefaults.standard.object(forKey: "background") as? Bool ?? true) }
    func applicationShouldHandleReopen(_ a: NSApplication, hasVisibleWindows: Bool) -> Bool { if !hasVisibleWindows { if let n = Navigator.shared { n.show() } else { LoginWindow.show() } }; return true }
    func applicationWillTerminate(_ n: Notification) { Voice.shared.leave(); Navigator.shared.map { $0.windowWillClose(n) } }
    func applicationSupportsSecureRestorableState(_ a: NSApplication) -> Bool { true }

    func applicationDockMenu(_ a: NSApplication) -> NSMenu? {
        guard Store.shared.isReady else { return nil }
        return .of([Status.online, .idle, .dnd, .invisible].map { st in MenuItem(st.label, on: Store.shared.status == st) { Store.shared.setStatus(st) } })
    }

    // MARK: Menu commands

    private var nav: Navigator? { Navigator.shared }
    @objc func settings(_ s: Any?) { SettingsWindow.show() }
    @objc func quickSwitch(_ s: Any?) { QuickSwitcher.show() }
    @objc func newMessage(_ s: Any?) { QuickSwitcher.show(people: true) }
    @objc func friends(_ s: Any?) { nav?.openFriends() }
    @objc func attach(_ s: Any?) { nav?.chat.composer.browse() }
    @objc func markRead(_ s: Any?) { if let c = nav?.channel { Store.shared.acknowledge(c) } }
    @objc func markServerRead(_ s: Any?) { if let g = Store.shared.guilds[nav?.guild ?? 0] { Store.shared.acknowledge(all: g.channels + g.threads) } }
    @objc func newest(_ s: Any?) { nav?.chat.goToPresent() }
    @objc func nextChannel(_ s: Any?) { nav?.step(1, unread: false) }
    @objc func previousChannel(_ s: Any?) { nav?.step(-1, unread: false) }
    @objc func nextUnread(_ s: Any?) { nav?.step(1, unread: true) }
    @objc func previousUnread(_ s: Any?) { nav?.step(-1, unread: true) }
    @objc func server(_ s: NSMenuItem) { nav?.openServer(s.tag) }
    @objc func mute(_ s: Any?) { Voice.shared.toggleMute() }
    @objc func deafen(_ s: Any?) { Voice.shared.toggleDeafen() }
    @objc func hangUp(_ s: Any?) { Voice.shared.leave() }
    @objc func back(_ s: Any?) { nav?.back(s) }
    @objc func forward(_ s: Any?) { nav?.forward(s) }
    @objc func findInChannel(_ s: Any?) { nav?.find(s) }
    @objc func channels(_ s: Any?) { nav?.toggleChannels() }
    @objc func members(_ s: Any?) { nav?.toggleMembers(s) }
    @objc func pins(_ s: Any?) { nav?.showPins(s) }
    @objc func threads(_ s: Any?) { nav?.showThreads(s) }
    @objc func inbox(_ s: Any?) { nav?.showInbox(s) }
    @objc func bigger(_ s: Any?) { size(1) }
    @objc func smaller(_ s: Any?) { size(-1) }
    @objc func normal(_ s: Any?) { size(0) }
    private func size(_ d: CGFloat) {
        Theme.fontSize = d == 0 ? 14 : max(11, min(24, Theme.fontSize + d))
        UserDefaults.standard.set(Double(Theme.fontSize), forKey: "fontSize")
        nav?.chat.reload()
    }
    @objc func mainWindow(_ s: Any?) { if let n = nav { n.show() } else { LoginWindow.show() } }
    @objc func website(_ s: Any?) { NSWorkspace.shared.open(URL(string: "https://github.com/d1ff1cult0/Macord")!) }

    func validateMenuItem(_ i: NSMenuItem) -> Bool {
        switch i.action {
        case #selector(mute), #selector(deafen):
            i.state = (i.action == #selector(mute) ? Voice.shared.muted : Voice.shared.deafened) ? .on : .off
            return true
        case #selector(hangUp): return Voice.shared.channel != nil
        case #selector(settings), #selector(mainWindow), #selector(website), #selector(bigger), #selector(smaller), #selector(normal): return true
        case #selector(attach), #selector(markRead), #selector(newest), #selector(pins), #selector(findInChannel): return nav?.channel != nil
        default: return Store.shared.isReady && nav != nil
        }
    }
}

enum MainMenu {
    static func build() -> NSMenu {
        let d = AppDelegate.self
        func item(_ t: String, _ a: Selector?, _ k: String = "", _ m: NSEvent.ModifierFlags = .command, tag: Int = 0) -> NSMenuItem {
            let i = NSMenuItem(title: t, action: a, keyEquivalent: k)
            i.keyEquivalentModifierMask = m
            i.tag = tag
            return i
        }
        func menu(_ t: String, _ items: [NSMenuItem]) -> NSMenuItem {
            let i = NSMenuItem(title: t, action: nil, keyEquivalent: "")
            let m = NSMenu(title: t)
            m.items = items
            i.submenu = m
            return i
        }
        let up = String(UnicodeScalar(NSUpArrowFunctionKey)!), down = String(UnicodeScalar(NSDownArrowFunctionKey)!)
        let services = menu("Services", [])
        let bar = NSMenu()
        let window = menu("Window", [item("Minimize", #selector(NSWindow.performMiniaturize), "m"), item("Zoom", #selector(NSWindow.performZoom)), .separator(), item("Macord", #selector(d.mainWindow), "0", [.command, .shift]), item("Bring All to Front", #selector(NSApplication.arrangeInFront))])
        let help = menu("Help", [item("Macord on GitHub", #selector(d.website))])
        var macord: [NSMenuItem] = []
        macord.append(item("About Macord", #selector(NSApplication.orderFrontStandardAboutPanel(_:))))
        macord.append(.separator())
        macord.append(item("Settings…", #selector(d.settings), ","))
        macord.append(.separator())
        macord.append(services)
        macord.append(.separator())
        macord.append(item("Hide Macord", #selector(NSApplication.hide), "h"))
        macord.append(item("Hide Others", #selector(NSApplication.hideOtherApplications), "h", [.command, .option]))
        macord.append(item("Show All", #selector(NSApplication.unhideAllApplications)))
        macord.append(.separator())
        macord.append(item("Quit Macord", #selector(NSApplication.terminate), "q"))
        bar.addItem(menu("Macord", macord))
        var file: [NSMenuItem] = []
        file.append(item("New Message…", #selector(d.newMessage), "n"))
        file.append(item("Attach File…", #selector(d.attach), "u"))
        file.append(.separator())
        file.append(item("Close Window", #selector(NSWindow.performClose), "w"))
        bar.addItem(menu("File", file))
        var edit: [NSMenuItem] = []
        edit.append(item("Undo", Selector(("undo:")), "z"))
        edit.append(item("Redo", Selector(("redo:")), "z", [.command, .shift]))
        edit.append(.separator())
        edit.append(item("Cut", #selector(NSText.cut), "x"))
        edit.append(item("Copy", #selector(NSText.copy(_:)), "c"))
        edit.append(item("Paste", #selector(NSText.paste), "v"))
        edit.append(item("Select All", #selector(NSText.selectAll), "a"))
        edit.append(.separator())
        edit.append(item("Search Messages", #selector(d.findInChannel), "f"))
        bar.addItem(menu("Edit", edit))
        var view: [NSMenuItem] = []
        view.append(item("Show or Hide Sidebar", #selector(d.channels), "s", [.command, .control]))
        view.append(item("Show or Hide Members", #selector(d.members), "m", [.command, .option]))
        view.append(item("Pinned Messages", #selector(d.pins), "p", [.command, .shift]))
        view.append(item("Threads", #selector(d.threads), "t", [.command, .shift]))
        view.append(item("Recent Mentions", #selector(d.inbox), "i"))
        view.append(.separator())
        view.append(item("Bigger Text", #selector(d.bigger), "+"))
        view.append(item("Smaller Text", #selector(d.smaller), "-"))
        view.append(item("Normal Text", #selector(d.normal), "0"))
        view.append(.separator())
        view.append(item("Enter Full Screen", #selector(NSWindow.toggleFullScreen), "f", [.command, .control]))
        bar.addItem(menu("View", view))
        var go: [NSMenuItem] = []
        go.append(item("Go To…", #selector(d.quickSwitch), "k"))
        go.append(item("Friends", #selector(d.friends), "l"))
        go.append(item("Newest Message", #selector(d.newest), "j"))
        go.append(.separator())
        go.append(item("Back", #selector(d.back), "["))
        go.append(item("Forward", #selector(d.forward), "]"))
        go.append(.separator())
        go.append(item("Next Channel", #selector(d.nextChannel), down, .option))
        go.append(item("Previous Channel", #selector(d.previousChannel), up, .option))
        go.append(item("Next Unread Channel", #selector(d.nextUnread), down, [.option, .shift]))
        go.append(item("Previous Unread Channel", #selector(d.previousUnread), up, [.option, .shift]))
        go.append(.separator())
        go.append(item("Mark Channel as Read", #selector(d.markRead), "r", [.command, .shift]))
        go.append(item("Mark Server as Read", #selector(d.markServerRead), "r", [.command, .option]))
        go.append(.separator())
        go.append(item("Direct Messages", #selector(d.server), "1"))
        for n in 1...8 { go.append(item("Server \(n)", #selector(d.server), String(n + 1), tag: n)) }
        bar.addItem(menu("Go", go))
        var voice: [NSMenuItem] = []
        voice.append(item("Mute", #selector(d.mute), "m", [.command, .shift]))
        voice.append(item("Deafen", #selector(d.deafen), "d", [.command, .shift]))
        voice.append(.separator())
        voice.append(item("Leave Call", #selector(d.hangUp), "e", [.command, .shift]))
        bar.addItem(menu("Voice", voice))
        bar.addItem(window)
        bar.addItem(help)
        NSApp.servicesMenu = services.submenu
        NSApp.windowsMenu = window.submenu
        NSApp.helpMenu = help.submenu
        return bar
    }
}
