import AppKit

/// The first window. You sign in by scanning a code with Discord on your phone, in a helper process that quits afterwards.
/// There's no sign-in page: Discord ends a login within seconds when another client than the one that made it uses it,
/// and a page's login belongs to a browser. This way Macord asks for its own.
final class LoginWindow: NSObject, NSWindowDelegate {
    private static var current: LoginWindow?
    private let window: NSWindow
    private let status = NSTextField(wrappingLabelWithString: "")
    private var helper: Process?
    private var output = Data()

    static func show(_ message: String = "") {
        if current == nil { current = LoginWindow() }
        current!.status.stringValue = message
        current!.window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    private override init() {
        window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 420, height: 440), styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: true)
        super.init()
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.delegate = self
        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.widthAnchor.constraint(equalToConstant: 104).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 104).isActive = true
        let title = NSTextField(labelWithString: "Welcome to Macord")
        title.font = .systemFont(ofSize: 24, weight: .bold)
        let qr = TextButton("Sign In with Your Phone", prominent: true) { [weak self] in self?.launch() }
        let note = NSTextField(wrappingLabelWithString: "Macord is not made by Discord. Discord's terms don't allow third-party apps to use your account, and it could act against accounts that do.")
        for l in [note, status] { l.alignment = .center; l.textColor = Theme.secondary; l.font = .systemFont(ofSize: 11.5); l.preferredMaxLayoutWidth = 320 }
        let s = NSStackView(views: [icon, title, qr, status, note])
        s.orientation = .vertical
        s.spacing = 12
        s.setCustomSpacing(22, after: title)
        qr.widthAnchor.constraint(equalToConstant: 240).isActive = true
        let v = NSView()
        s.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(s)
        NSLayoutConstraint.activate([s.centerXAnchor.constraint(equalTo: v.centerXAnchor), s.centerYAnchor.constraint(equalTo: v.centerYAnchor), s.widthAnchor.constraint(equalToConstant: 340)])
        window.contentView = v
        window.center()
    }

    private func launch() {
        helper?.terminate()
        let folder = Bundle.main.executableURL!.deletingLastPathComponent()
        let bundled = folder.deletingLastPathComponent().appendingPathComponent("Helpers/MacordLogin")
        let p = Process()
        p.executableURL = FileManager.default.isExecutableFile(atPath: bundled.path) ? bundled : folder.appendingPathComponent("MacordLogin")
        p.environment = ProcessInfo.processInfo.environment.merging(["MACORD_USER_AGENT": Client.userAgent, "MACORD_PROPERTIES": Client.encodedProperties]) { $1 }
        let pipe = Pipe()
        p.standardOutput = pipe
        output = Data()
        status.stringValue = "Waiting for you to sign in…"
        pipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            DispatchQueue.main.async {
                guard let self, self.helper === p else { return }
                if d.isEmpty { h.readabilityHandler = nil; self.finished() } else { self.output.append(d) }
            }
        }
        do { try p.run(); helper = p } catch { status.stringValue = "The sign-in window couldn't open: \(error.localizedDescription)" }
    }

    private func finished() {
        helper = nil
        let s = String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        output = Data()
        guard s.hasPrefix("token ") else { status.stringValue = s.hasPrefix("error ") ? String(s.dropFirst(6)) : ""; return }
        let token = String(s.dropFirst(6))
        Keychain.token = token
        window.close()
        AppDelegate.shared.enter(token)
    }

    func windowWillClose(_ n: Notification) { helper?.terminate(); helper = nil; DispatchQueue.main.async { LoginWindow.current = nil } }
}
