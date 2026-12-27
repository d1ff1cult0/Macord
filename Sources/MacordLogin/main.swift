import AppKit
import CoreImage
import CryptoKit
import OSLog
import WebKit

// Signs in and hands the result to Macord over a pipe. Runs as its own process so that WebKit's
// memory goes away with it. Prints "token …" or "error …" on standard output and quits.

let log = Logger(subsystem: "io.github.d1ff1cult0.macord", category: "login")

/// The token must only ever travel to the app that started us, not to a terminal or a file.
var output = stat()
guard fstat(1, &output) == 0, output.st_mode & S_IFMT == S_IFIFO else {
    FileHandle.standardError.write(Data("MacordLogin is started by Macord.\n".utf8))
    exit(1)
}

func finish(_ line: String) -> Never {
    FileHandle.standardOutput.write(Data(line.utf8))
    exit(0)
}

// MARK: - discord.com's own page

final class WebLogin: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
    let window: NSWindow
    private let web: WKWebView

    override init() {
        let c = WKWebViewConfiguration()
        // Nothing stays on disk: no cookies, no cache.
        c.websiteDataStore = .nonPersistent()
        // Once you've signed in, the page starts sending its token to Discord's API. It also sends
        // other things in the same header, to other places, so look at where each one goes.
        let script = """
        (() => {
          const report = (url, value) => {
            try {
              const u = new URL(url, location.href);
              if (value && u.protocol === "https:" && u.host === "discord.com" && u.pathname.startsWith("/api/"))
                window.webkit.messageHandlers.token.postMessage([String(value), u.pathname]);
            } catch (e) {}
          };
          const open = XMLHttpRequest.prototype.open, header = XMLHttpRequest.prototype.setRequestHeader, targets = new WeakMap();
          XMLHttpRequest.prototype.open = function (method, url) { targets.set(this, url); return open.apply(this, arguments); };
          XMLHttpRequest.prototype.setRequestHeader = function (name, value) {
            if (String(name).toLowerCase() === "authorization") report(targets.get(this), value);
            return header.apply(this, arguments);
          };
          const original = window.fetch;
          window.fetch = function (input, init) {
            try {
              const h = new Headers((init && init.headers) || (input instanceof Request ? input.headers : undefined));
              if (h.has("authorization")) report(input instanceof Request ? input.url : input, h.get("authorization"));
            } catch (e) {}
            return original.apply(this, arguments);
          };
        })();
        """
        c.userContentController.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        web = WKWebView(frame: CGRect(x: 0, y: 0, width: 880, height: 640), configuration: c)
        window = NSWindow(contentRect: web.frame, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        super.init()
        c.userContentController.add(self, name: "token")
        web.navigationDelegate = self
        web.uiDelegate = self
        window.contentView = web
        window.title = "discord.com — Sign in"
        web.load(URLRequest(url: URL(string: "https://discord.com/login")!))
    }

    private var tried: Set<String> = []

    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        guard m.frameInfo.isMainFrame, m.frameInfo.securityOrigin.protocol == "https", m.frameInfo.securityOrigin.host == "discord.com",
              let parts = m.body as? [String], parts.count == 2, parts[0].count > 20, tried.insert(parts[0]).inserted else { return }
        check(parts[0], seenAt: parts[1])
    }

    /// Only a value that Discord recognises as a login counts. Anything else is ignored, and we keep waiting.
    private func check(_ t: String, seenAt path: String, attempt: Int = 0) {
        var r = URLRequest(url: URL(string: "https://discord.com/api/v9/users/@me")!)
        r.setValue(t, forHTTPHeaderField: "Authorization")
        r.setValue("Macord (macOS; arm64)", forHTTPHeaderField: "User-Agent")
        URLSession(configuration: .ephemeral).dataTask(with: r) { [weak self] _, response, _ in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            // Its shape and Discord's verdict, never the value itself.
            log.notice("candidate from \(path, privacy: .public): \(t.count) characters, status \(status)")
            DispatchQueue.main.async {
                if status == 200 { finish("token " + t) }
                if status != 401, attempt < 5 { DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self?.check(t, seenAt: path, attempt: attempt + 1) } }
            }
        }.resume()
    }

    /// The page may only be discord.com; links elsewhere open in the browser.
    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard a.targetFrame?.isMainFrame ?? true, let u = a.request.url else { decisionHandler(.allow); return }
        if u.scheme == "https", u.host == "discord.com" { decisionHandler(.allow); return }
        if a.navigationType == .linkActivated, u.scheme == "https" { NSWorkspace.shared.open(u) }
        decisionHandler(u.absoluteString == "about:blank" ? .allow : .cancel)
    }
    func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let u = a.request.url, u.scheme == "https" { NSWorkspace.shared.open(u) }
        return nil
    }
    func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) {
        if (e as NSError).code != NSURLErrorCancelled { finish("error Couldn't open discord.com: \(e.localizedDescription)") }
    }
}

// MARK: - QR code

final class CodeLogin: NSObject {
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 380, height: 470), styleMask: [.titled, .closable], backing: .buffered, defer: false)
    private let picture = NSImageView()
    private let status = NSTextField(wrappingLabelWithString: "Getting a code…")
    private var key: SecKey!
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
        var r = URLRequest(url: URL(string: "wss://remote-auth-gateway.discord.gg/?v=2")!)
        r.setValue("https://discord.com", forHTTPHeaderField: "Origin")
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
            exchange(t)
        case "cancel":
            picture.alphaValue = 1
            connect()
        default: break
        }
    }

    private func exchange(_ ticket: String) {
        status.stringValue = "Signing in…"
        var r = URLRequest(url: URL(string: "https://discord.com/api/v9/users/@me/remote-auth/login")!)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue("Macord (macOS; arm64)", forHTTPHeaderField: "User-Agent")
        r.httpBody = try? JSONSerialization.data(withJSONObject: ["ticket": ticket])
        session.dataTask(with: r) { d, _, e in
            DispatchQueue.main.async {
                let j = d.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
                if let t = self.decrypt(j["encrypted_token"]) { finish("token " + String(decoding: t, as: UTF8.self)) }
                finish(j["captcha_key"] != nil ? "error Discord wants a captcha for this. Use the sign-in page instead." : "error " + (j["message"] as? String ?? e?.localizedDescription ?? "Discord didn't accept the code."))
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

// MARK: - Start

final class Delegate: NSObject, NSApplicationDelegate {
    var web: WebLogin?, code: CodeLogin?
    func applicationDidFinishLaunching(_ n: Notification) {
        // Pasting a password needs an Edit menu.
        let bar = NSMenu(), item = NSMenuItem(), edit = NSMenu(title: "Edit")
        for (t, a, k) in [("Cut", #selector(NSText.cut(_:)), "x"), ("Copy", #selector(NSText.copy(_:)), "c"), ("Paste", #selector(NSText.paste(_:)), "v"), ("Select All", #selector(NSText.selectAll(_:)), "a"), ("Close", #selector(NSWindow.performClose(_:)), "w")] { edit.addItem(withTitle: t, action: a, keyEquivalent: k) }
        bar.addItem(NSMenuItem())
        item.submenu = edit
        bar.addItem(item)
        NSApp.mainMenu = bar
        let w: NSWindow
        if CommandLine.arguments.contains("qr") { code = CodeLogin(); w = code!.window } else { web = WebLogin(); w = web!.window }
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
