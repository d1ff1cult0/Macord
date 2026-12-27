import AppKit
import CoreImage
import CryptoKit
import OSLog
import WebKit

// Signs in and hands the result to Macord over a pipe. Runs as its own process so that the memory
// it needs goes away with it. Prints "token …" or "error …" on standard output and quits.

let log = Logger(subsystem: "io.github.d1ff1cult0.macord", category: "login")

/// The token must only ever travel to the app that started us, not to a terminal or a file.
var output = stat()
guard fstat(1, &output) == 0, output.st_mode & S_IFMT == S_IFIFO else {
    FileHandle.standardError.write(Data("MacordLogin is started by Macord.\n".utf8))
    exit(1)
}

#if DEBUG
/// The mock server plays the phone and Discord, and answers its own captcha.
let mock = ProcessInfo.processInfo.environment["MACORD_MOCK"]
#else
let mock: String? = nil
#endif

func finish(_ line: String) -> Never {
    FileHandle.standardOutput.write(Data(line.utf8))
    exit(0)
}

/// Who we say we are, handed over by the app. Discord ties a login to the client that asked for it,
/// so the login has to be requested under the same name the app will use it with: Macord's own.
let userAgent = ProcessInfo.processInfo.environment["MACORD_USER_AGENT"] ?? "Macord (macOS; arm64)"
let properties = ProcessInfo.processInfo.environment["MACORD_PROPERTIES"]

// MARK: - QR code

final class CodeLogin: NSObject {
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 380, height: 470), styleMask: [.titled, .closable], backing: .buffered, defer: false)
    private let picture = NSImageView()
    private let status = NSTextField(wrappingLabelWithString: "Getting a code…")
    private var key: SecKey!
    private var content: NSView!
    private var captcha: Captcha?
    private var socket: URLSessionWebSocketTask?
    private var heart: Timer?
    private let session = URLSession(configuration: .ephemeral)

    override init() {
        super.init()
        window.title = "Sign in with a QR code"
        let title = NSTextField(wrappingLabelWithString: "On your phone, open Discord › Settings › Scan QR Code and point it here.")
        for l in [title, status] { l.alignment = .center; l.preferredMaxLayoutWidth = 300 }
        status.textColor = .secondaryLabelColor
        picture.wantsLayer = true
        picture.layer!.backgroundColor = .white
        picture.layer!.cornerRadius = 18
        picture.imageScaling = .scaleNone
        picture.widthAnchor.constraint(equalToConstant: 270).isActive = true
        picture.heightAnchor.constraint(equalToConstant: 270).isActive = true
        let s = NSStackView(views: [title, picture, status])
        s.orientation = .vertical
        s.spacing = 18
        s.edgeInsets = NSEdgeInsets(top: 24, left: 30, bottom: 24, right: 30)
        content = s
        window.contentView = s
        connect()
    }

    private static func url64(_ d: Data) -> String { d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }

    private var publicKey: Data {
        let raw = SecKeyCopyExternalRepresentation(SecKeyCopyPublicKey(key)!, nil)! as Data
        // SecKey gives the bare PKCS#1 key; the server wants it wrapped as SubjectPublicKeyInfo.
        return Data([0x30, 0x82, 0x01, 0x22, 0x30, 0x0D, 0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01, 0x05, 0x00, 0x03, 0x82, 0x01, 0x0F, 0x00]) + raw
    }

    private func decrypt(_ s: Any?) -> Data? {
        guard let d = (s as? String).flatMap({ Data(base64Encoded: $0) }) else { return nil }
        return SecKeyCreateDecryptedData(key, .rsaEncryptionOAEPSHA256, d as CFData, nil) as Data?
    }

    private func connect() {
        heart?.invalidate()
        socket?.cancel()
        guard let k = SecKeyCreateRandomKey([kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048] as CFDictionary, nil) else { finish("error Couldn't make a key.") }
        key = k
        var r = URLRequest(url: URL(string: mock.map { "ws://\($0)/remote-auth" } ?? "wss://remote-auth-gateway.discord.gg/?v=2")!)
        r.setValue("https://discord.com", forHTTPHeaderField: "Origin")
        r.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        socket = session.webSocketTask(with: r)
        socket!.resume()
        receive(socket!)
    }

    private func send(_ d: [String: Any]) {
        guard let j = try? JSONSerialization.data(withJSONObject: d) else { return }
        socket?.send(.string(String(decoding: j, as: UTF8.self))) { _ in }
    }

    private func receive(_ s: URLSessionWebSocketTask) {
        s.receive { [weak self] r in
            DispatchQueue.main.async {
                guard let self, self.socket === s else { return }
                switch r {
                case .success(let m):
                    var d = Data()
                    if case .string(let t) = m { d = Data(t.utf8) } else if case .data(let x) = m { d = x }
                    if let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] { self.handle(j) }
                    self.receive(s)
                case .failure:
                    // Codes expire after a couple of minutes: get another one.
                    self.picture.image = nil
                    self.status.stringValue = "Getting a new code…"
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.connect() }
                }
            }
        }
    }

    private func handle(_ j: [String: Any]) {
        switch j["op"] as? String {
        case "hello":
            let ms = j["heartbeat_interval"] as? Double ?? 41250
            heart = Timer.scheduledTimer(withTimeInterval: ms / 1000, repeats: true) { [weak self] _ in self?.send(["op": "heartbeat"]) }
            send(["op": "init", "encoded_public_key": publicKey.base64EncodedString()])
        case "nonce_proof":
            guard let n = decrypt(j["encrypted_nonce"]) else { connect(); return }
            send(["op": "nonce_proof", "nonce": CodeLogin.url64(n)])
        case "pending_remote_init":
            let expected = CodeLogin.url64(Data(SHA256.hash(data: publicKey)))
            guard let f = j["fingerprint"] as? String, f == expected else { connect(); return }
            show("https://discord.com/ra/" + f)
            status.stringValue = "The code works for about two minutes."
        case "pending_ticket":
            let who = decrypt(j["encrypted_user_payload"]).map { String(decoding: $0, as: UTF8.self) }?.split(separator: ":", maxSplits: 3).last.map(String.init)
            status.stringValue = "Confirm on your phone" + (who.map { " to sign in as \($0)." } ?? ".")
            picture.alphaValue = 0.25
        case "pending_login":
            guard let t = j["ticket"] as? String else { connect(); return }
            // The code did its work, and Discord hangs up now. A new code would mean a new key,
            // and the login that's coming is encrypted for this one.
            heart?.invalidate()
            socket?.cancel()
            socket = nil
            exchange(t)
        case "cancel":
            picture.alphaValue = 1
            connect()
        default: break
        }
    }

    /// Trades the ticket for the login. Discord may want a captcha first: then you solve it here, and we ask again.
    private func exchange(_ ticket: String, solved: [String: String] = [:], round: Int = 0) {
        status.stringValue = "Signing in…"
        var r = URLRequest(url: URL(string: (mock.map { "http://\($0)" } ?? "https://discord.com") + "/api/v9/users/@me/remote-auth/login")!)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if let properties { r.setValue(properties, forHTTPHeaderField: "X-Super-Properties") }
        for (k, v) in solved { r.setValue(v, forHTTPHeaderField: k) }
        r.httpBody = try? JSONSerialization.data(withJSONObject: ["ticket": ticket])
        session.dataTask(with: r) { d, response, e in
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            let j = d.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            let why = (j["captcha_key"] as? [String])?.joined(separator: ", ") ?? "none"
            log.notice("ticket exchange: status \(code), code \(j["code"] as? Int ?? 0), captcha: \(why, privacy: .public)")
            DispatchQueue.main.async {
                if let t = self.decrypt(j["encrypted_token"]) { finish("token " + String(decoding: t, as: UTF8.self)) }
                guard j["captcha_key"] != nil else { finish("error " + (j["message"] as? String ?? e?.localizedDescription ?? "Discord didn't accept the code.")) }
                guard round < 3 else { finish("error Discord didn't accept the captcha (\(why)). It didn't sign you in.") }
                guard j["captcha_service"] as? String == "hcaptcha", let key = j["captcha_sitekey"] as? String else { finish("error Discord asked for a kind of captcha Macord can't show. It didn't sign you in.") }
                self.captcha = Captcha(key: key, data: j["captcha_rqdata"] as? String, again: round > 0, in: self.window) { answer in
                    self.captcha = nil
                    var h = ["X-Captcha-Key": answer]
                    if let s = j["captcha_session_id"] as? String { h["X-Captcha-Session-Id"] = s }
                    if let t = j["captcha_rqtoken"] as? String { h["X-Captcha-Rqtoken"] = t }
                    self.window.contentView = self.content
                    self.picture.isHidden = true
                    self.exchange(ticket, solved: h, round: round + 1)
                }
            }
        }.resume()
    }

    private func show(_ s: String) {
        let f = CIFilter(name: "CIQRCodeGenerator")!
        f.setValue(Data(s.utf8), forKey: "inputMessage")
        f.setValue("M", forKey: "inputCorrectionLevel")
        guard let i = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 6, y: 6)), let c = CIContext().createCGImage(i, from: i.extent) else { return }
        picture.alphaValue = 1
        picture.image = NSImage(cgImage: c, size: CGSize(width: c.width, height: c.height))
    }
}

// MARK: - Captcha

/// Shows hCaptcha's own box, for you to solve. WebKit only loads when Discord asks for this.
/// The page says it's Macord's: it isn't discord.com, and doesn't claim to be.
final class Captcha: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
    private let web: WKWebView
    private let done: (String) -> Void
    private let title = NSTextField(wrappingLabelWithString: "")

    init(key: String, data: String?, again: Bool, in window: NSWindow, done: @escaping (String) -> Void) {
        self.done = done
        let c = WKWebViewConfiguration()
        c.websiteDataStore = .nonPersistent()
        web = WKWebView(frame: CGRect(x: 0, y: 0, width: 480, height: 620), configuration: c)
        super.init()
        c.userContentController.add(self, name: "captcha")
        web.navigationDelegate = self
        web.uiDelegate = self
        web.setValue(false, forKey: "drawsBackground")
        title.stringValue = again ? "Discord didn't accept that one. Try once more:" : "Discord wants to know you're a person. Tick the box to go on."
        title.alignment = .center
        title.font = .systemFont(ofSize: 14, weight: .medium)
        let s = NSStackView(views: [title, web])
        s.orientation = .vertical
        s.spacing = 14
        s.edgeInsets = NSEdgeInsets(top: 20, left: 10, bottom: 10, right: 10)
        NSLayoutConstraint.activate([web.widthAnchor.constraint(equalToConstant: 480), web.heightAnchor.constraint(equalToConstant: 620)])
        window.title = "Sign in: captcha"
        window.contentView = s
        window.setContentSize(CGSize(width: 500, height: 700))
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        // JSON strings are valid JavaScript; "<" is escaped so nothing can close the script.
        let options = ["key": key, "data": data ?? ""]
        let j = String(decoding: (try? JSONSerialization.data(withJSONObject: options)) ?? Data("{}".utf8), as: UTF8.self).replacingOccurrences(of: "<", with: "\\u003c")
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        web.loadHTMLString("""
        <!doctype html><meta charset="utf-8">
        <body style="margin:0;display:flex;justify-content:center"><div id="box"></div>
        <script>
        const o = \(j), say = (k, v) => webkit.messageHandlers.captcha.postMessage([k, String(v)]);
        function ready() {
          try {
            const id = hcaptcha.render("box", { sitekey: o.key, theme: "\(dark ? "dark" : "light")",
              callback: t => say("solved", t), "error-callback": e => say("error", e) });
            if (o.data) hcaptcha.setData(id, { rqdata: o.data });
            say("ready", "");
          } catch (e) { say("failed", e); }
        }
        </script>
        \(mock == nil ? #"<script src="https://js.hcaptcha.com/1/api.js?onload=ready&render=explicit&recaptchacompat=off" async defer onerror="say('failed', 'no connection')"></script>"# : #"<script>setTimeout(() => say("solved", "mock " + o.key + " " + o.data), 3000)</script>"#)
        """, baseURL: URL(string: "https://macord.invalid/"))
    }

    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        guard m.frameInfo.isMainFrame, let p = m.body as? [String], p.count == 2 else { return }
        switch p[0] {
        case "solved": log.notice("captcha solved"); done(p[1])
        case "error": log.notice("captcha error: \(p[1], privacy: .public)"); title.stringValue = "The captcha gave an error (\(p[1])). Tick the box to try again."
        case "failed": finish("error The captcha couldn't load: \(p[1]).")
        default: log.notice("captcha shown")
        }
    }

    /// Only hCaptcha's frames load here. Its links (privacy, terms) open in the browser.
    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let u = a.request.url else { decisionHandler(.cancel); return }
        let host = u.host ?? ""
        let own = u.absoluteString == "https://macord.invalid/" || u.scheme == "about"
        decisionHandler(own || (a.targetFrame?.isMainFrame == false && (host == "hcaptcha.com" || host.hasSuffix(".hcaptcha.com"))) ? .allow : .cancel)
    }
    func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let u = a.request.url, u.scheme == "https" { NSWorkspace.shared.open(u) }
        return nil
    }
}

// MARK: - Start

final class Delegate: NSObject, NSApplicationDelegate {
    var code: CodeLogin?, test: Captcha?
    func applicationDidFinishLaunching(_ n: Notification) {
        let bar = NSMenu(), item = NSMenuItem(), edit = NSMenu(title: "Window")
        for (t, a, k) in [("Close", #selector(NSWindow.performClose(_:)), "w")] { edit.addItem(withTitle: t, action: a, keyEquivalent: k) }
        bar.addItem(NSMenuItem())
        item.submenu = edit
        bar.addItem(item)
        NSApp.mainMenu = bar
        #if DEBUG
        // Shows the box for a given key, to see that it works. Says how long the answer is and quits.
        if let k = ProcessInfo.processInfo.environment["MACORD_TEST_CAPTCHA"] {
            let w = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 500, height: 700), styleMask: [.titled, .closable], backing: .buffered, defer: false)
            test = Captcha(key: k, data: nil, again: false, in: w) { finish("answer of \($0.count) characters") }
            return
        }
        #endif
        code = CodeLogin()
        let w = code!.window
        w.center()
        w.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ a: NSApplication) -> Bool { true }
}

let delegate = Delegate()
NSApplication.shared.setActivationPolicy(.accessory)
NSApplication.shared.delegate = delegate
NSApplication.shared.run()
