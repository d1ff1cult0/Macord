import CryptoKit
import Foundation

/// One media connection: a voice channel, a call, or a stream. It signs in over a WebSocket, then
/// sends and receives encrypted RTP over UDP.
final class RTC: NSObject, URLSessionWebSocketDelegate {
    struct Place {
        var server: Snowflake, channel: Snowflake
        /// What the encryption group is called.
        var group: Snowflake
        var user: Snowflake
        var session: String, token: String, endpoint: String
    }
    enum State: Equatable { case connecting, connected, reconnecting, ended(String?) }

    let place: Place
    let queue = DispatchQueue(label: "rtc", qos: .userInteractive)
    /// On the main thread.
    var onState: ((State) -> Void)?
    var onPrivacy: ((Bool, String?) -> Void)?
    /// Who has a camera or screen to look at.
    var onVideoSource: ((Snowflake, Bool) -> Void)?
    /// On `queue`.
    var onAudio: ((Snowflake, Data, UInt16, UInt32) -> Void)?
    var onFrame: ((Snowflake, Data) -> Void)?
    var onKeyframeWanted: (() -> Void)?

    private lazy var operations: OperationQueue = { let q = OperationQueue(); q.underlyingQueue = queue; q.maxConcurrentOperationCount = 1; return q }()
    private var session: URLSession?
    private var socket: URLSessionWebSocketTask?
    private var heartbeat: DispatchSourceTimer?
    private var acknowledged = true
    private var sequence = -1
    private var attempts = 0
    private var canResume = false
    private var closed = false

    private var fd: Int32 = -1
    private var reader: DispatchSourceRead?
    private var ssrc: UInt32 = 0
    private var videoSSRC: UInt32 = 0, repairSSRC: UInt32 = 0
    private var cipher: Cipher?
    private let dave: Dave
    private var transitions: [Int: Int] = [:]
    private var daveVersion = 0

    private var people: [UInt32: Snowflake] = [:]
    private var repairs: [UInt32: UInt32] = [:]
    private var videos: [UInt32: VideoReceiver] = [:]
    /// Whose picture we want, and how good.
    private var wanted: [Snowflake: Int] = [:]
    private var sources: [Snowflake: UInt32] = [:]
    private var tick: DispatchSourceTimer?

    private var audioSequence = UInt16.random(in: 0...UInt16.max), audioTime = UInt32.random(in: 0...UInt32.max)
    private var speaking = false
    private var videoSequence = UInt16.random(in: 0...UInt16.max), repairSequence = UInt16.random(in: 0...UInt16.max)
    private var history: [UInt16: Data] = [:]
    private var historyOrder: [UInt16] = []
    private var sent: (packets: UInt32, bytes: UInt32, time: UInt32) = (0, 0, 0)

    /// 1 for a voice, 2 for the sound of a shared screen.
    var speakingFlag = 1

    static let opus: UInt8 = 120, h264: UInt8 = 103, rtx: UInt8 = 104

    init(_ p: Place, signer: P256.Signing.PrivateKey = Dave.identity) {
        place = p
        dave = Dave(user: p.user, group: p.group, signer: signer)
        super.init()
    }

    func start() { queue.async { self.open() } }

    func stop() {
        queue.async { [self] in
            guard !closed else { return }
            closed = true
            teardown()
        }
    }

    private func report(_ s: State) { DispatchQueue.main.async { self.onState?(s) } }
    private func reportPrivacy() { let on = dave.isEncrypted, code = dave.code; DispatchQueue.main.async { self.onPrivacy?(on, code) } }

    // MARK: Signalling

    private func open() {
        guard !closed else { return }
        socket?.cancel(with: .goingAway, reason: nil)
        session?.invalidateAndCancel()
        heartbeat?.cancel()
        report(canResume ? .reconnecting : .connecting)
        let scheme = place.endpoint.hasPrefix("localhost") ? "ws" : "wss"
        guard let url = URL(string: "\(scheme)://\(place.endpoint)/?v=9") else { end("Discord gave an address that doesn't work."); return }
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil
        c.httpAdditionalHeaders = ["User-Agent": Client.userAgent]
        let s = URLSession(configuration: c, delegate: self, delegateQueue: operations)
        session = s
        let t = s.webSocketTask(with: url)
        socket = t
        acknowledged = true
        t.resume()
        receive(t)
    }

    private func receive(_ t: URLSessionWebSocketTask) {
        t.receive { [weak self] r in
            guard let self else { return }
            self.queue.async {
                guard t === self.socket, !self.closed else { return }
                switch r {
                case .success(.string(let s)): self.handle(JSON.parse(s)); self.receive(t)
                case .success(.data(let d)): self.handle(binary: d); self.receive(t)
                case .failure: self.dropped(t.closeCode.rawValue)
                default: break
                }
            }
        }
    }

    func urlSession(_ s: URLSession, webSocketTask t: URLSessionWebSocketTask, didCloseWith code: URLSessionWebSocketTask.CloseCode, reason: Data?) { if t === socket { dropped(code.rawValue) } }

    private func dropped(_ code: Int) {
        guard !closed, socket != nil else { return }
        socket = nil
        heartbeat?.cancel()
        switch code {
        case 4014, 4022: end(nil); return
        case 4017: end("This call needs a kind of encryption Macord couldn't set up."); return
        case 4004, 4011, 4016, 4021: end("Discord's voice server turned us away (\(code))."); return
        case 4006, 4009: canResume = false
        default: break
        }
        attempts += 1
        if attempts > 6 { end("Lost the connection to the voice server."); return }
        report(.reconnecting)
        queue.asyncAfter(deadline: .now() + min(8, pow(2, Double(attempts)) / 4)) { [weak self] in self?.open() }
    }

    private func end(_ why: String?) {
        guard !closed else { return }
        closed = true
        teardown()
        report(.ended(why))
    }

    private func teardown() {
        heartbeat?.cancel(); heartbeat = nil
        tick?.cancel(); tick = nil
        socket?.cancel(with: .normalClosure, reason: nil); socket = nil
        session?.invalidateAndCancel(); session = nil
        closeUDP()
        videos = [:]
        onAudio = nil; onFrame = nil; onKeyframeWanted = nil
    }

    private func transmit(_ op: Int, _ d: Any) {
        guard let j = try? JSONSerialization.data(withJSONObject: ["op": op, "d": d]) else { return }
        socket?.send(.string(String(decoding: j, as: UTF8.self))) { _ in }
    }
    private func transmit(binary op: UInt8, _ d: Data) { socket?.send(.data(Data([op]) + d)) { _ in } }

    private func beat() {
        guard acknowledged else { dropped(0); return }
        acknowledged = false
        transmit(3, ["t": Int(Date().timeIntervalSince1970 * 1000), "seq_ack": sequence])
    }

    private func handle(_ j: JSON) {
        if let s = j["seq"].int { sequence = s }
        let d = j["d"]
        switch j["op"].int {
        case 8:
            let every = min(d["heartbeat_interval"].double ?? 13750, 15000) / 1000
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + every, repeating: every, leeway: .milliseconds(500))
            t.setEventHandler { [weak self] in self?.beat() }
            t.resume()
            heartbeat = t
            var hello: [String: Any] = ["server_id": String(place.server), "channel_id": String(place.channel), "session_id": place.session, "token": place.token]
            if canResume { hello["seq_ack"] = sequence; transmit(7, hello); return }
            hello["user_id"] = String(place.user)
            hello["video"] = true
            hello["streams"] = [["type": "video", "rid": "100", "quality": 100] as [String: Any]]
            hello["max_dave_protocol_version"] = Dave.protocolVersion
            transmit(0, hello)
        case 3: beat()
        case 6: acknowledged = true
        case 9: attempts = 0; report(.connected)
        case 2:
            ssrc = UInt32(truncatingIfNeeded: d["ssrc"].uint ?? 0)
            let s = d["streams"].first { _ in true }
            videoSSRC = UInt32(truncatingIfNeeded: s?["ssrc"].uint ?? 0)
            repairSSRC = UInt32(truncatingIfNeeded: s?["rtx_ssrc"].uint ?? 0)
            let modes = d["modes"].map(\.text)
            guard let mode = Cipher.modes.first(where: modes.contains) else { end("The voice server speaks no encryption that Macord knows."); return }
            connect(d["ip"].text, d["port"].int ?? 0) { [weak self] ip, port in
                self?.transmit(1, ["protocol": "udp", "data": ["address": ip, "port": port, "mode": mode] as [String: Any], "codecs": [
                    ["name": "opus", "type": "audio", "priority": 1000, "payload_type": Int(RTC.opus)] as [String: Any],
                    ["name": "H264", "type": "video", "priority": 1000, "payload_type": Int(RTC.h264), "rtx_payload_type": Int(RTC.rtx), "encode": true, "decode": true],
                ]])
            }
        case 4:
            cipher = Cipher(mode: d["mode"].text, key: Data(d["secret_key"].map { UInt8(truncatingIfNeeded: $0.uint ?? 0) }))
            canResume = true
            attempts = 0
            daveVersion = d["dave_protocol_version"].int ?? 0
            dave.reset()
            if daveVersion > 0 { sendKeyPackage() } else { dave.execute(version: 0) }
            transmit(5, ["speaking": 0, "delay": 0, "ssrc": Int(ssrc)])
            transmit(12, ["audio_ssrc": Int(ssrc), "video_ssrc": 0, "rtx_ssrc": 0, "streams": [Any]()] as [String: Any])
            sendWants()
            startTicking()
            report(.connected)
            reportPrivacy()
        case 5: if d["user_id"].id != 0, let s = d["ssrc"].uint { people[UInt32(truncatingIfNeeded: s)] = d["user_id"].id }
        case 11: for u in d["user_ids"] { dave.expected.insert(u.id) }
        case 13:
            let u = d["user_id"].id
            dave.expected.remove(u)
            people = people.filter { $0.value != u }
            if sources.removeValue(forKey: u) != nil { DispatchQueue.main.async { self.onVideoSource?(u, false) } }
        case 12:
            let u = d["user_id"].id
            guard u != 0, u != place.user else { return }
            dave.expected.insert(u)
            if let a = d["audio_ssrc"].uint, a != 0 { people[UInt32(truncatingIfNeeded: a)] = u }
            var main = UInt32(truncatingIfNeeded: d["video_ssrc"].uint ?? 0), best = -1
            for s in d["streams"] {
                let v = UInt32(truncatingIfNeeded: s["ssrc"].uint ?? 0), q = s["quality"].int ?? 0
                people[v] = u
                if let r = s["rtx_ssrc"].uint { repairs[UInt32(truncatingIfNeeded: r)] = v }
                if s["active"].bool, q > best { best = q; main = v }
            }
            if main != 0 { people[main] = u }
            sources[u] = main == 0 ? nil : main
            sendWants()
            DispatchQueue.main.async { self.onVideoSource?(u, main != 0) }
        case 21:
            let id = d["transition_id"].int ?? 0
            daveVersion = d["protocol_version"].int ?? 0
            prepared(id)
        case 22:
            let id = d["transition_id"].int ?? 0
            if let v = transitions.removeValue(forKey: id) { dave.execute(version: v); reportPrivacy() }
        case 24:
            daveVersion = d["protocol_version"].int ?? daveVersion
            if d["epoch"].int == 1 { dave.reset(); sendKeyPackage() }
        default: break
        }
    }

    private func prepared(_ id: Int) {
        if id == 0 { dave.execute(version: daveVersion); reportPrivacy() } else {
            transitions[id] = daveVersion
            transmit(23, ["transition_id": id])
        }
    }

    private func sendKeyPackage() { if let k = dave.keyPackage() { transmit(binary: 26, k) } }

    private func handle(binary d: Data) {
        guard d.count >= 3 else { return }
        let d = Data(d)
        sequence = Int(d[0]) << 8 | Int(d[1])
        let body = Data(d[3...])
        switch d[2] {
        case 25: dave.setExternal(body)
        case 27: if let answer = dave.proposals(body) { transmit(binary: 28, answer) }
        case 29, 30:
            guard body.count > 2 else { return }
            let id = Int(body[0]) << 8 | Int(body[1]), message = Data(body[2...])
            switch d[2] == 29 ? dave.commit(message) : dave.welcome(message) {
            case .ready: prepared(id)
            case .ignored: break
            case .broken:
                transmit(31, ["transition_id": id])
                dave.reset()
                sendKeyPackage()
            }
        default: break
        }
    }

    // MARK: UDP

    private var discovered: ((String, Int) -> Void)?

    private func closeUDP() { reader?.cancel(); reader = nil; fd = -1; cipher = nil }

    private func connect(_ ip: String, _ port: Int, _ then: @escaping (String, Int) -> Void) {
        closeUDP()
        var hints = addrinfo(), info: UnsafeMutablePointer<addrinfo>?
        hints.ai_socktype = SOCK_DGRAM
        hints.ai_flags = AI_NUMERICSERV
        guard getaddrinfo(ip, String(port), &hints, &info) == 0, let a = info else { end("Couldn't find the voice server."); return }
        defer { freeaddrinfo(info) }
        let s = Darwin.socket(a.pointee.ai_family, SOCK_DGRAM, 0)
        guard s >= 0, Darwin.connect(s, a.pointee.ai_addr, a.pointee.ai_addrlen) == 0 else { end("Couldn't reach the voice server."); return }
        _ = fcntl(s, F_SETFL, O_NONBLOCK)
        var room: Int32 = 1 << 20
        setsockopt(s, SOL_SOCKET, SO_RCVBUF, &room, 4)
        var service: Int32 = NET_SERVICE_TYPE_VO
        setsockopt(s, SOL_SOCKET, SO_NET_SERVICE_TYPE, &service, 4)
        fd = s
        let r = DispatchSource.makeReadSource(fileDescriptor: s, queue: queue)
        var buffer = [UInt8](repeating: 0, count: 2048)
        r.setEventHandler { [weak self] in
            while true {
                let n = recv(s, &buffer, buffer.count, 0)
                guard n > 0, let self else { return }
                autoreleasepool { self.packet(Data(buffer[0..<n])) }
            }
        }
        r.setCancelHandler { Darwin.close(s) }
        r.resume()
        reader = r
        discovered = then
        discover(0)
    }

    private func discover(_ n: Int) {
        guard discovered != nil, !closed else { return }
        if n == 5 { end("The voice server doesn't answer. A firewall may be blocking UDP."); return }
        put(Data([0, 1, 0, 70]).u32(ssrc) + Data(count: 66))
        queue.asyncAfter(deadline: .now() + 1) { [weak self] in self?.discover(n + 1) }
    }

    private func put(_ d: Data) { if fd >= 0 { d.withUnsafeBytes { _ = Darwin.send(fd, $0.baseAddress, d.count, 0) } } }

    private var pings: UInt32 = 0
    /// Keeps the hole in the router open, reports on what we sent, and chases missing video.
    private func startTicking() {
        tick?.cancel()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 1, repeating: 5, leeway: .seconds(1))
        t.setEventHandler { [weak self] in
            guard let self else { return }
            self.pings += 1
            self.put(Data().u32(0x1337CAFE).u32(self.pings))
            self.sendReport()
        }
        t.resume()
        tick = t
    }

    private static func number(_ d: Data, _ i: Int, _ n: Int) -> UInt32 { d[i..<i + n].reduce(0) { $0 << 8 | UInt32($1) } }

    private func packet(_ d: Data) {
        guard d.count >= 8 else { return }
        if d[0] == 0, d[1] == 2, d.count >= 74 {
            let ip = String(decoding: d[8..<72].prefix { $0 != 0 }, as: UTF8.self)
            discovered?(ip, Int(RTC.number(d, 72, 2)))
            discovered = nil
            return
        }
        guard d[0] >> 6 == 2, let cipher else { return }
        if (200...206).contains(d[1]) { if let body = cipher.open(d, header: 8) { feedback(d[1], d[0] & 31, body) }; return }
        guard d.count > 12 + 20 else { return }
        var header = 12 + Int(d[0] & 15) * 4
        let extended = d[0] & 0x10 != 0
        if extended { header += 4 }
        guard d.count > header, var body = cipher.open(d, header: header) else { return }
        if extended {
            let skip = Int(RTC.number(d, header - 2, 2)) * 4
            guard body.count >= skip else { return }
            body = Data(body[skip...])
        }
        if d[0] & 0x20 != 0, let n = body.last { guard Int(n) <= body.count else { return }; body = Data(body.dropLast(Int(n))) }
        let type = d[1] & 0x7F, marker = d[1] & 0x80 != 0
        let seq = UInt16(RTC.number(d, 2, 2)), time = RTC.number(d, 4, 4), from = RTC.number(d, 8, 4)
        switch type {
        case RTC.opus:
            guard let user = people[from], !body.isEmpty, let frame = dave.decrypt(body, from: user) else { return }
            onAudio?(user, frame, seq, time)
        case RTC.h264: video(from, seq, time, marker, body)
        case RTC.rtx:
            guard body.count > 2, let main = repairs[from] else { return }
            video(main, UInt16(RTC.number(body, 0, 2)), time, marker, Data(body[2...]))
        default: break
        }
    }

    // MARK: Sending sound

    /// One 20 ms packet of Opus, or nil when there's nothing to say.
    func send(audio: Data?) {
        queue.async { [self] in
            guard let cipher, !closed else { return }
            if let audio {
                if !speaking { speaking = true; transmit(5, ["speaking": speakingFlag, "delay": 0, "ssrc": Int(ssrc)]) }
                sound(audio, cipher)
            } else if speaking {
                speaking = false
                // Five frames of silence, so the other side doesn't guess how the last word went on.
                for _ in 0..<5 { sound(Dave.silence, cipher) }
                transmit(5, ["speaking": 0, "delay": 0, "ssrc": Int(ssrc)])
            } else { audioTime &+= 960 }
        }
    }

    private func sound(_ opus: Data, _ cipher: Cipher) {
        guard let frame = dave.encrypt(opus) else { return }
        audioSequence &+= 1
        audioTime &+= 960
        put(cipher.seal(Data([0x80, RTC.opus]).u16(audioSequence).u32(audioTime).u32(ssrc), frame))
    }

    // MARK: Receiving pictures

    /// Asks the server for somebody's picture. Zero stops it.
    func watch(_ user: Snowflake, quality: Int) {
        queue.async { [self] in
            wanted[user] = quality > 0 ? quality : nil
            if quality == 0, let s = sources[user] { videos[s] = nil }
            sendWants()
        }
    }

    private func sendWants() {
        guard cipher != nil else { return }
        var d: [String: Any] = ["any": 0]
        for (u, s) in sources { d[String(s)] = wanted[u] ?? 0 }
        transmit(15, d)
    }

    private func video(_ from: UInt32, _ seq: UInt16, _ time: UInt32, _ marker: Bool, _ body: Data) {
        guard let user = people[from], wanted[user] != nil else { return }
        let v = videos[from] ?? { let v = VideoReceiver(); videos[from] = v; needKeyframe(from); return v }()
        for f in v.add(seq, time, marker, body) {
            guard let frame = dave.decrypt(f, from: user) else { v.waitForKeyframe(); continue }
            if v.accepts(frame) { onFrame?(user, frame) }
        }
        let missing = v.missing()
        if !missing.isEmpty { nack(from, missing) }
        if v.wantsKeyframe { needKeyframe(from) }
    }

    func refresh(_ user: Snowflake) { queue.async { [self] in if let s = sources[user] { needKeyframe(s) } } }

    private var asked: [UInt32: Date] = [:]
    private func needKeyframe(_ s: UInt32) {
        guard let cipher, -(asked[s]?.timeIntervalSinceNow ?? -9) > 0.5 else { return }
        asked[s] = Date()
        put(cipher.seal(Data([0x81, 206, 0, 2]).u32(ssrc), Data().u32(s)))
    }
    private func nack(_ s: UInt32, _ list: [UInt16]) {
        guard let cipher else { return }
        var body = Data().u32(s), i = 0
        while i < list.count {
            let first = list[i]
            var mask: UInt16 = 0
            i += 1
            while i < list.count, list[i] &- first <= 16 { mask |= 1 << (list[i] &- first - 1); i += 1 }
            body = body.u16(first).u16(mask)
        }
        put(cipher.seal(Data([0x81, 205]).u16(UInt16(body.count / 4 + 1)).u32(ssrc), body))
    }

    private func feedback(_ type: UInt8, _ kind: UInt8, _ body: Data) {
        guard body.count >= 4 else { return }
        if type == 206, kind == 1 || kind == 4 { onKeyframeWanted?() }
        if type == 205, kind == 1, let cipher {
            for i in stride(from: 4, to: body.count - 3, by: 4) {
                let first = UInt16(RTC.number(body, i, 2)), mask = RTC.number(body, i + 2, 2)
                for k in 0...16 where k == 0 || mask >> (k - 1) & 1 == 1 {
                    let seq = first &+ UInt16(k)
                    guard let old = history[seq], repairSSRC != 0 else { continue }
                    repairSequence &+= 1
                    let header = Data([old[0], old[1] & 0x80 | RTC.rtx]).u16(repairSequence) + old[4..<8] + Data().u32(repairSSRC) + old[12..<16]
                    let extras = Int(RTC.number(old, 14, 2)) * 4
                    put(cipher.seal(header, Data(old[16..<16 + extras]).u16(seq) + old[(16 + extras)...]))
                }
            }
        }
    }

    // MARK: Sending pictures

    func setVideo(_ on: Bool, width: Int = 0, height: Int = 0, fps: Int = 30, bitrate: Int = 0) {
        queue.async { [self] in
            guard videoSSRC != 0 else { return }
            var stream: [String: Any] = ["type": "video", "rid": "100", "quality": 100, "ssrc": Int(videoSSRC), "rtx_ssrc": Int(repairSSRC), "active": on]
            if on { stream["max_bitrate"] = bitrate; stream["max_framerate"] = fps; stream["max_resolution"] = ["type": "fixed", "width": width, "height": height] as [String: Any] }
            transmit(12, ["audio_ssrc": Int(ssrc), "video_ssrc": on ? Int(videoSSRC) : 0, "rtx_ssrc": on ? Int(repairSSRC) : 0, "streams": (on ? [stream] : []) as [Any]] as [String: Any])
            if !on { history = [:]; historyOrder = [] }
        }
    }

    /// An H.264 frame with start codes.
    func send(video frame: Data, time: UInt32) {
        queue.async { [self] in
            guard let cipher, videoSSRC != 0, !closed else { return }
            let (clean, clear) = H264.readable(frame)
            guard let sealed = dave.encrypt(clean, clear: clear, avoidStartCodes: true) else { return }
            let parts = H264.packets(sealed)
            for (i, p) in parts.enumerated() {
                videoSequence &+= 1
                let extras = Data([5 << 4 | 1]).u16(videoSequence) + Data([6 << 4 | 2, 0, 0, 0, 11 << 4 | 2]) + Data("100".utf8) + Data([0])
                let header = Data([0x90, (i == parts.count - 1 ? 0x80 : 0) | RTC.h264]).u16(videoSequence).u32(time).u32(videoSSRC).u16(0xBEDE).u16(UInt16(extras.count / 4))
                put(cipher.seal(header, extras + p))
                history[videoSequence] = header + extras + p
                historyOrder.append(videoSequence)
                if historyOrder.count > 400 { history[historyOrder.removeFirst()] = nil }
                sent.packets &+= 1
                sent.bytes &+= UInt32(p.count)
            }
            sent.time = time
        }
    }

    private func sendReport() {
        guard let cipher, sent.packets > 0 else { return }
        let now = Date().timeIntervalSince1970 + 2_208_988_800
        let body = Data().u32(UInt32(now)).u32(UInt32((now - floor(now)) * 4_294_967_295)).u32(sent.time).u32(sent.packets).u32(sent.bytes)
        put(cipher.seal(Data([0x80, 200, 0, 6]).u32(videoSSRC), body))
    }
}

/// The layer between us and the voice server.
struct Cipher {
    static let modes = ["aead_aes256_gcm_rtpsize", "aead_xchacha20_poly1305_rtpsize"]
    private let key: Data
    private let gcm: Bool
    private final class Counter { var n = UInt32.random(in: 0...1 << 24) }
    private let counter = Counter()

    init(mode: String, key: Data) { self.key = key; gcm = mode == Cipher.modes[0] }

    func seal(_ header: Data, _ body: Data) -> Data {
        counter.n &+= 1
        let n = Data().u32(counter.n)
        let box: Data
        if gcm {
            guard let b = try? AES.GCM.seal(body, using: SymmetricKey(data: key), nonce: .init(data: n + Data(count: 8)), authenticating: header) else { return Data() }
            box = b.ciphertext + b.tag
        } else {
            let (k, i) = Cipher.extend(key, n + Data(count: 20))
            guard let b = try? ChaChaPoly.seal(body, using: k, nonce: i, authenticating: header) else { return Data() }
            box = b.ciphertext + b.tag
        }
        return header + box + n
    }

    func open(_ d: Data, header: Int) -> Data? {
        guard d.count >= header + 20 else { return nil }
        let end = d.count - 4, n = Data(d[end...]), aad = d[..<header], text = d[header..<end - 16], tag = d[(end - 16)..<end]
        if gcm {
            guard let i = try? AES.GCM.Nonce(data: n + Data(count: 8)), let b = try? AES.GCM.SealedBox(nonce: i, ciphertext: text, tag: tag) else { return nil }
            return try? AES.GCM.open(b, using: SymmetricKey(data: key), authenticating: aad)
        }
        let (k, i) = Cipher.extend(key, n + Data(count: 20))
        guard let b = try? ChaChaPoly.SealedBox(nonce: i, ciphertext: text, tag: tag) else { return nil }
        return try? ChaChaPoly.open(b, using: k, authenticating: aad)
    }

    /// XChaCha20: the first part of the long nonce goes into the key.
    static func extend(_ key: Data, _ nonce: Data) -> (SymmetricKey, ChaChaPoly.Nonce) {
        let all = Array("expand 32-byte k".utf8) + key + nonce.prefix(16)
        var s = (0..<12).map { i in all[(i * 4)..<(i * 4 + 4)].reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) } }
        s += (12..<16).map { i in all[(i * 4)..<(i * 4 + 4)].reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) } }
        func turn(_ a: Int, _ b: Int, _ c: Int, _ d: Int) {
            func r(_ x: UInt32, _ n: UInt32) -> UInt32 { x << n | x >> (32 - n) }
            s[a] &+= s[b]; s[d] = r(s[d] ^ s[a], 16); s[c] &+= s[d]; s[b] = r(s[b] ^ s[c], 12)
            s[a] &+= s[b]; s[d] = r(s[d] ^ s[a], 8); s[c] &+= s[d]; s[b] = r(s[b] ^ s[c], 7)
        }
        for _ in 0..<10 { turn(0, 4, 8, 12); turn(1, 5, 9, 13); turn(2, 6, 10, 14); turn(3, 7, 11, 15); turn(0, 5, 10, 15); turn(1, 6, 11, 12); turn(2, 7, 8, 13); turn(3, 4, 9, 14) }
        var k = Data()
        for w in Array(s[0..<4]) + Array(s[12..<16]) { withUnsafeBytes(of: w.littleEndian) { k.append(contentsOf: $0) } }
        return (SymmetricKey(data: k), try! ChaChaPoly.Nonce(data: Data(count: 4) + nonce.suffix(8)))
    }
}
