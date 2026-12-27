import AppKit

/// Commands on standard input, for scripted tests, benchmarks and the README's pictures.
/// Only listens when Macord talks to the mock server; it does nothing in normal use.
enum TestConsole {
    static func start() {
        guard Endpoint.mock != nil else { return }
        FileHandle.standardInput.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            for l in String(decoding: d, as: UTF8.self).split(separator: "\n") { DispatchQueue.main.async { run(l.split(separator: " ", maxSplits: 1).map(String.init)) } }
        }
    }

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
        case "profile": if let u = s.user(s.log(n.channel?.id ?? 0).messages.last?.author.id ?? 0) { n.profile(u, from: nil) }
        case "picker": Picker.show(arg == "gifs" ? .gifs : .emoji, for: n.channel!, from: n.chat.composer) { _ in }
        case "appearance": NSApp.appearance = NSAppearance(named: arg == "dark" ? .darkAqua : .aqua)
        case "size": let p = arg.split(separator: "x").compactMap { Double($0) }; if p.count == 2 { n.window.setContentSize(CGSize(width: p[0], height: p[1])) }
        case "reply": if let m = s.log(n.channel?.id ?? 0).messages.last { n.chat.composer.begin(reply: m) }
        case "close": n.window.performClose(nil)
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
