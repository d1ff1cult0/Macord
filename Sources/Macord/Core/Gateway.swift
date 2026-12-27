import Foundation

/// The persistent connection that delivers everything that happens on Discord.
final class Gateway: NSObject, URLSessionWebSocketDelegate {
    enum State { case idle, connecting, connected, waiting }

    /// Called on the gateway queue. READY is big, so the store parses it there.
    var onEvent: ((String, JSON) -> Void)?
    /// Called on the main thread.
    var onState: ((State) -> Void)?
    var onAuthenticationFailed: (() -> Void)?
    var onDisconnect: (() -> Void)?

    private let queue = DispatchQueue(label: "gateway", qos: .userInitiated)
    private lazy var operations: OperationQueue = { let q = OperationQueue(); q.underlyingQueue = queue; q.maxConcurrentOperationCount = 1; return q }()
    private var session: URLSession?
    private var socket: URLSessionWebSocketTask?
    private var inflater = InflateStream()
    private var token = ""
    private var sequence: Int?
    private var sessionID: String?
    private var resumeURL: String?
    private var heartbeat: DispatchSourceTimer?
    private var acknowledged = true
    private var attempts = 0
    private var active = false
    private var generation = 0
    private(set) var ping: Double = 0
    private var beatSent = Date()
    /// Sent again after every fresh identify.
    var presence: () -> [String: Any] = { ["status": "unknown", "since": 0, "activities": [Any](), "afk": false] }

    private static let capabilities: Int = [0, 1, 2, 3, 4, 5, 9, 10, 12, 13, 14].reduce(0) { $0 | 1 << $1 }

    func connect(token: String) {
        queue.async { [self] in
            self.token = token
            active = true
            sessionID = nil
            sequence = nil
            resumeURL = nil
            attempts = 0
            open()
        }
    }

    /// Discord can hand out a new login while connected; the old one stops working.
    func renew(token: String) { queue.async { [self] in if active { self.token = token } } }

    func disconnect() {
        queue.async { [self] in
            active = false
            sessionID = nil
            close(code: .normalClosure)
            report(.idle)
        }
    }

    /// Skips the backoff, for when the network or the Mac wakes up.
    func reconnectNow() {
        queue.async { [self] in
            guard active else { return }
            attempts = 0
            open()
        }
    }

    func send(_ op: Int, _ payload: Any) {
        queue.async { [self] in transmit(op, payload) }
    }

    private func report(_ s: State) { DispatchQueue.main.async { self.onState?(s) } }

    private func open() {
        close(code: .goingAway)
        generation += 1
        inflater = InflateStream()
        acknowledged = true
        report(.connecting)
        let base = (sessionID != nil ? resumeURL : nil) ?? Endpoint.gateway
        guard let url = URL(string: base + "/?encoding=json&v=9&compress=zlib-stream") else { return }
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil
        c.httpAdditionalHeaders = ["User-Agent": Client.userAgent]
        let s = URLSession(configuration: c, delegate: self, delegateQueue: operations)
        session = s
        let t = s.webSocketTask(with: url)
        t.maximumMessageSize = 64 << 20
        socket = t
        t.resume()
        receive(t)
    }

    private func close(code: URLSessionWebSocketTask.CloseCode) {
        heartbeat?.cancel()
        heartbeat = nil
        socket?.cancel(with: code, reason: nil)
        socket = nil
        session?.invalidateAndCancel()
        session = nil
    }

    private func receive(_ t: URLSessionWebSocketTask) {
        t.receive { [weak self] result in
            guard let self else { return }
            self.queue.async {
                guard t === self.socket else { return }
                switch result {
                case .success(let message):
                    autoreleasepool {
                        switch message {
                        case .data(let d): if let doc = self.inflater.message(d) { self.handle(doc.root) } else { self.dropped() }
                        case .string(let s): self.handle(JSON.parse(s))
                        @unknown default: break
                        }
                    }
                    if t === self.socket { self.receive(t) }
                case .failure:
                    self.dropped(code: t.closeCode.rawValue)
                }
            }
        }
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        guard webSocketTask === socket else { return }
        dropped(code: closeCode.rawValue)
    }

    private func dropped(code: Int = 0) {
        guard active else { return }
        log.notice("gateway closed: \(code)")
        close(code: .goingAway)
        if code == 4004 {
            active = false
            DispatchQueue.main.async { self.onAuthenticationFailed?() }
            return
        }
        if [4003, 4007, 4009].contains(code) { sessionID = nil; sequence = nil }
        DispatchQueue.main.async { self.onDisconnect?() }
        report(.waiting)
        attempts += 1
        if attempts > 5 { sessionID = nil }
        let delay = min(60, pow(2, Double(min(attempts, 6))) / 2) + .random(in: 0...1)
        let g = generation
        queue.asyncAfter(deadline: .now() + delay) { [self] in if active, g == generation { open() } }
    }

    private func handle(_ j: JSON) {
        if let s = j["s"].int { sequence = s }
        switch j["op"].int {
        case 0:
            let name = j["t"].text
            let d = j["d"]
            if name == "READY" {
                sessionID = d["session_id"].string
                resumeURL = Endpoint.mock == nil ? d["resume_gateway_url"].string : nil
            }
            if name == "READY" || name == "RESUMED" { attempts = 0; report(.connected) }
            onEvent?(name, d)
        case 1: beat()
        case 7: open()
        case 9:
            if !j["d"].bool { sessionID = nil; sequence = nil }
            let g = generation
            queue.asyncAfter(deadline: .now() + .random(in: 1...4)) { [self] in if active, g == generation { open() } }
        case 10:
            startHeartbeat(every: j["d"]["heartbeat_interval"].double ?? 41250)
            identify()
        case 11:
            acknowledged = true
            ping = Date().timeIntervalSince(beatSent) * 1000
        default: break
        }
    }

    private func identify() {
        if let sessionID, let sequence {
            transmit(6, ["token": token, "session_id": sessionID, "seq": sequence])
            return
        }
        transmit(2, [
            "token": token, "capabilities": Gateway.capabilities, "properties": Client.properties, "compress": false,
            "presence": DispatchQueue.main.sync { presence() },
            "client_state": ["guild_versions": [String: Int]()],
        ])
    }

    private func startHeartbeat(every ms: Double) {
        let t = DispatchSource.makeTimerSource(queue: queue)
        // Generous leeway lets macOS batch the wake-up with others.
        t.schedule(deadline: .now() + ms / 1000 * .random(in: 0.1...0.9), repeating: ms / 1000, leeway: .seconds(2))
        t.setEventHandler { [weak self] in
            guard let self else { return }
            guard self.acknowledged else { self.dropped(); return }
            self.beat()
        }
        t.resume()
        heartbeat = t
    }

    private func beat() {
        acknowledged = false
        beatSent = Date()
        transmit(1, sequence as Any? ?? NSNull())
    }

    private func transmit(_ op: Int, _ payload: Any) {
        guard let socket, let data = try? JSONSerialization.data(withJSONObject: ["op": op, "d": payload]) else { return }
        socket.send(.string(String(decoding: data, as: UTF8.self))) { _ in }
    }
}
