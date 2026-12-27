import AppKit

/// Commands on standard input, for scripted tests, benchmarks and the README's pictures.
/// Only listens when Macord talks to the mock server; it does nothing in normal use.
enum TestConsole {
    static func start() {
        guard Endpoint.mock != nil else { return }
        FileHandle.standardInput.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            for l in String(decoding: d, as: UTF8.self).split(separator: "\n") { let c = l.split(separator: " ", maxSplits: 1).map(String.init); RunLoop.main.perform(inModes: [.common, .modalPanel]) { run(c) }; CFRunLoopWakeUp(CFRunLoopGetMain()) }
        }
    }

    #if DEBUG
    private static var server: TestVoiceServer?
    private static var guests: [TestGuest] = []
    #endif

    private static func last(_ n: Navigator) -> Message? { Store.shared.log(n.channel?.id ?? 0).messages.last }
    private static func say(_ s: String) { print(s); fflush(stdout) }

    private static func run(_ c: [String]) {
        guard let n = Navigator.shared, let name = c.first else { return }
        let arg = c.count > 1 ? c[1] : "", s = Store.shared
        switch name {
        case "mem": Memory.trim(); say("mem \(Memory.footprint >> 10)")
        case "release": n.releaseMemory(); say("released")
        case "shot": shot(arg)
        case "guild": n.openServer(Int(arg) ?? 0)
        case "channel": if let g = s.guilds[n.guild] { let l = s.sidebar(g).flatMap(\.channels); if let x = l.first(where: { $0.name == arg }) ?? Int(arg).flatMap({ l[safe: $0] }) { n.open(x) } }
        case "dm": if let x = Int(arg).flatMap({ s.privateChannels[safe: $0] }) { n.open(x) }
        case "friends": n.openFriends()
        case "type": n.chat.composer.focus(); n.chat.composer.text.insertText(arg, replacementRange: n.chat.composer.text.selectedRange())
        case "send": n.chat.composer.send()
        case "scroll": n.chat.list.scroll.contentView.scroll(to: CGPoint(x: 0, y: n.chat.list.scroll.contentView.bounds.minY + CGFloat(Double(arg) ?? 0)))
        case "inspect": n.inspect(arg == "pins" ? .pins : arg == "inbox" ? .inbox : arg == "threads" ? .threads : arg.hasPrefix("search ") ? .search(String(arg.dropFirst(7))) : .members)
        case "switcher": QuickSwitcher.show()
        case "settings": SettingsWindow.show()
        case "server": if let g = s.guilds[n.channel?.guildID ?? 0] { ServerSettings.show(g, page: Int(arg) ?? 0) }
        case "role": if let g = s.guilds.values.first(where: { $0.ownerID == s.me.id }) { ServerSettings.edit(role: Int(arg) ?? 0, of: g) }
        case "board": if let c = n.channel, let v = n.window.contentView { SoundboardView.show(for: c, from: v) }
        case "rights": if let c = n.channel { ChannelRights(c)?.present(in: nil) }
        case "stage":
            guard let c = s.guilds.values.first(where: { $0.ownerID == s.me.id })?.channels.first(where: { $0.type == .stage }) else { say("stage: none"); return }
            if arg == "open" { n.open(c) } else if arg == "hand" { Voice.shared.raiseHand(true) } else if arg == "speak" { Voice.shared.speak(true) } else if arg == "listen" { Voice.shared.speak(false) } else if arg.hasPrefix("topic ") { Actions.stage(c, topic: String(arg.dropFirst(6)), live: s.guilds[c.guildID]?.stages[c.id] != nil) } else if arg == "end" { Actions.endStage(c) }
            say("stage place=\(Voice.shared.place) muted=\(Voice.shared.muted) topic=\(s.guilds[c.guildID]?.stages[c.id] ?? "none")")
        case "sound": if let c = Voice.shared.channel { Soundboard.shared.load(c.guildID) { l, _ in if let x = l?.first { Soundboard.shared.send(x, in: c) } } }; say("sounds played: \(Soundboard.shared.played)")
        case "profile": if let u = s.user(s.log(n.channel?.id ?? 0).messages.last?.author.id ?? 0) { n.profile(u, from: nil) }
        case "picker": Picker.show(arg == "gifs" ? .gifs : .emoji, for: n.channel!, from: n.chat.composer) { _ in }
        case "appearance": NSApp.appearance = NSAppearance(named: arg == "dark" ? .darkAqua : .aqua)
        case "size": let p = arg.split(separator: "x").compactMap { Double($0) }; if p.count == 2 { n.window.setContentSize(CGSize(width: p[0], height: p[1])) }
        case "reply": if let m = s.log(n.channel?.id ?? 0).messages.last { n.chat.composer.begin(reply: m) }
        case "edit": if let m = last(n) { Actions.edit(m, arg) }
        case "delete": if let m = last(n) { Actions.delete(m) }
        case "react": if let m = last(n) { Actions.toggle(m, Emoji(id: 0, name: arg)) }
        case "vote": if let m = s.log(n.channel?.id ?? 0).messages.last(where: { $0.extras?.poll != nil }) { Actions.vote(m, [1]) }
        case "attach": n.chat.composer.attach([URL(fileURLWithPath: arg)])
        case "poll": if let c = n.channel { Actions.send("", to: c, extra: ["poll": ["question": ["text": arg], "answers": ["Yes", "No"].map { ["poll_media": ["text": $0]] }, "allow_multiselect": false, "duration": 24, "layout_type": 1] as [String: Any]]) }
        case "last": if let m = last(n) { say("last id=\(m.id) text=\(m.content) edited=\(m.edited != nil) files=\(m.attachments.count) reactions=\(m.reactions.map { "\($0.emoji.name)\($0.count)" }) delivery=\(m.delivery)") }
        case "rail": s.log(n.channel?.id ?? 0).messages.suffix(4).forEach { say("  \($0.author.name): \($0.content.prefix(60))") }
        #if DEBUG
        case "party":
            // A voice server with company: two people in the channel, one with a camera, and a shared screen.
            guard let g = s.guilds.values.first(where: { !$0.voice.isEmpty }), let c = g.voice.values.first.flatMap({ s.channels[$0.channelID] }) else { say("party: nobody around"); return }
            n.open(c)
            server = try? TestVoiceServer(port: 8790)
            let ids = s.occupants(c).map(\.user.id)
            guests = ids.prefix(2).enumerated().map { TestGuest($1, channel: c.id, port: 8790, video: $0 == 1) }
            if let id = ids.first(where: { g.voice[$0]?.stream ?? false }) { guests.append(TestGuest(id, channel: 4999, port: 8790, video: true)) }
        case "ring": if let c = s.privateChannels.first { s.gateway.onEvent?("CALL_CREATE", JSON.parse("{\"channel_id\":\"\(c.id)\",\"ringing\":[\"\(s.me.id)\"],\"voice_states\":[]}")) }
        #endif
        case "join": if let c = n.channel { Voice.shared.join(c) }
        case "leave": Voice.shared.leave()
        case "mute": Voice.shared.toggleMute()
        case "watch": if let c = n.channel, let p = s.occupants(c).first(where: { $0.state.stream }) { Voice.shared.watch(p.user.id) }
        case "call": guard let c = n.channel else { say("call no channel"); return }; let v = Voice.shared; say("call state=\(v.stateText) private=\(v.isPrivate) speaking=\(s.occupants(c).filter { v.isSpeaking($0.user.id) }.count) cameras=\(v.cameras.count)")
        case "close": n.window.performClose(nil)
        case "clips":
            func find(_ l: CALayer) -> [MotionLayer] { (l as? MotionLayer).map { [$0] } ?? (l.sublayers ?? []).flatMap(find) }
            let c = (Picker.current?.contentViewController?.view.layer).map(find) ?? []
            say("clips \(c.count): " + c.map(\.testState).joined(separator: " "))
        case "click":
            // From the top left, through the window like a real click.
            let p = arg.split(separator: ",").compactMap { Double($0) }
            guard p.count == 2 else { return }
            let at = CGPoint(x: p[0], y: n.window.frame.height - p[1])
            for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let e = NSEvent.mouseEvent(with: t, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: n.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { NSApp.postEvent(e, atStart: false) }
            }
        case "press":
            // The first button with this name, in the frontmost window that has one. Only for checking forms.
            func find(_ v: NSView) -> NSButton? { if v.isHidden { return nil }; if let b = v as? NSButton, b.title == arg || b.accessibilityLabel() == arg { return b }; for x in v.subviews { if let b = find(x) { return b } }; return nil }
            let b = ([NSApp.modalWindow].compactMap { $0 } + NSApp.orderedWindows).lazy.compactMap { ($0.contentView?.superview).flatMap(find) }.first
            say("press \(arg): \(b == nil ? "not found" : "ok")")
            RunLoop.main.perform(inModes: [.common, .modalPanel]) { b?.performClick(nil) }
        case "segment":
            func all(_ v: NSView) -> [NSSegmentedControl] { (v as? NSSegmentedControl).map { [$0] } ?? v.subviews.flatMap(all) }
            for w in NSApp.orderedWindows { if let c = w.contentView.map(all)?.first(where: { $0.accessibilityLabel() == arg }) { c.selectedSegment = 0; say("segment ok"); break } }
        case "write": n.window.childWindows?.first?.firstResponder?.insertText(arg) ?? n.window.firstResponder?.insertText(arg)
        case "wake": NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        case "gif": (Picker.current?.contentViewController as? Picker)?.search(arg)
        case "members":
            let l = n.channel.flatMap { s.memberList($0) }
            say("members names=\(l?.items.filter { $0 != nil }.count ?? 0) online=\(l?.online ?? 0) list=\(l?.id ?? "-")")
        case "state": say("state guild=\(n.guild) channel=\(n.channel.map { s.title($0) } ?? "-") messages=\(n.channel.map { s.log($0.id).messages.count } ?? 0) bottom=\(n.chat.list.isAtBottom) users=\(s.users.count)")
        default: say("unknown \(name)")
        }
    }

    /// An app may always photograph its own windows.
    private static func shot(_ path: String) {
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { say("shot unavailable"); return }
        let capture = unsafeBitCast(f, to: Capture.self)
        for (i, w) in NSApp.windows.filter({ $0.isVisible && $0.windowNumber > 0 }).enumerated() {
            guard let image = capture(.null, 8, UInt32(w.windowNumber), 1)?.takeRetainedValue() else { say("shot failed"); continue }
            let to = i == 0 ? path : path.replacingOccurrences(of: ".png", with: "-\(i).png")
            try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: to))
            say("shot \(to) \(image.width)x\(image.height)")
        }
    }
}
