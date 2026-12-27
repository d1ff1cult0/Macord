#if DEBUG
import CryptoKit
import Foundation
import CoreGraphics
import CoreMedia
import CoreVideo
import Network

/// A voice server for tests: signalling, key exchange and forwarding, all on this Mac.
final class TestVoiceServer {
    private final class Client {
        let c: NWConnection
        var user: Snowflake = 0, room: Snowflake = 0
        var ssrc: UInt32 = 0
        var cipher: Cipher!
        var address: sockaddr_storage?, length: socklen_t = 0
        var package: Data?
        var member = false
        var wants: [String: Int] = [:]
        var video: [String: Any]?
        var sequence: UInt16 = 0
        init(_ c: NWConnection) { self.c = c }
    }
    private final class Room {
        let key = P256.Signing.PrivateKey()
        var clients: [Client] = []
        var epoch: UInt64 = 0, leaves: [Snowflake?] = [], transition = 0, busy = false, wanted = false
        var ready: Set<Snowflake> = []
    }
    private let queue = DispatchQueue(label: "voice server")
    private var listener: NWListener!
    private var rooms: [Snowflake: Room] = [:]
    private var clients: [Client] = []
    private var fd: Int32 = -1
    private var source: DispatchSourceRead?
    private var next: UInt32 = 1000
    let port: UInt16
    /// Pretends every tenth packet got lost.
    var lossy = false
    private var passed = 0

    init(port: UInt16) throws {
        self.port = port
        let p = NWParameters.tcp
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        p.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .init(rawValue: port)!)
        p.allowLocalEndpointReuse = true
        listener = try NWListener(using: p)
        listener.stateUpdateHandler = { if case .failed(let e) = $0 { print("voice server: \(e)") } }
        listener.newConnectionHandler = { [unowned self] c in let k = Client(c); clients.append(k); c.start(queue: queue); json(k, 8, ["heartbeat_interval": 5000, "v": 9]); read(k) }
        listener.start(queue: queue)
        fd = socket(AF_INET, SOCK_DGRAM, 0)
        var a = sockaddr_in(sin_len: 16, sin_family: UInt8(AF_INET), sin_port: port.bigEndian, sin_addr: .init(s_addr: inet_addr("127.0.0.1")), sin_zero: (0, 0, 0, 0, 0, 0, 0, 0))
        _ = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, 16) } }
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source!.setEventHandler { [unowned self] in datagram() }
        source!.resume()
    }

    private func write(_ k: Client, _ d: Data, _ op: NWProtocolWebSocket.Opcode) { k.c.send(content: d, contentContext: .init(identifier: "m", metadata: [NWProtocolWebSocket.Metadata(opcode: op)]), completion: .idempotent) }
    private func json(_ k: Client, _ op: Int, _ d: Any) { k.sequence += 1; write(k, try! JSONSerialization.data(withJSONObject: ["op": op, "d": d, "seq": Int(k.sequence)]), .text) }
    private func binary(_ k: Client, _ op: UInt8, _ d: Data) { k.sequence += 1; write(k, Data().u16(k.sequence).u8(op) + d, .binary) }

    private func read(_ k: Client) {
        k.c.receiveMessage { [weak self] d, ctx, _, e in
            guard let self else { return }
            let op = (ctx?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata)?.opcode
            guard e == nil, let d, op == .text || op == .binary else { self.gone(k); return }
            if op == .text { self.text(k, JSON.parse(String(decoding: d, as: UTF8.self))) } else { self.binary(k, Data(d)) }
            self.read(k)
        }
    }

    private func gone(_ k: Client) {
        clients.removeAll { $0 === k }
        guard let r = rooms[k.room], r.clients.contains(where: { $0 === k }) else { return }
        r.clients.removeAll { $0 === k }
        for o in r.clients { json(o, 13, ["user_id": String(k.user)]) }
        r.wanted = true
        rekey(r)
    }

    private func text(_ k: Client, _ j: JSON) {
        let d = j["d"]
        switch j["op"].int {
        case 0:
            k.user = d["user_id"].id
            k.room = d["channel_id"].id
            next += 10
            k.ssrc = next
            json(k, 2, ["ssrc": Int(k.ssrc), "ip": "127.0.0.1", "port": Int(port), "modes": Cipher.modes, "streams": [["type": "video", "rid": "100", "quality": 100, "ssrc": Int(k.ssrc) + 1, "rtx_ssrc": Int(k.ssrc) + 2, "active": false] as [String: Any]]] as [String: Any])
        case 1:
            let key = Data((0..<32).map { _ in UInt8.random(in: 0...255) }), mode = d["data"]["mode"].text
            k.cipher = Cipher(mode: mode, key: key)
            json(k, 4, ["mode": mode, "secret_key": key.map(Int.init), "dave_protocol_version": 1, "audio_codec": "opus", "video_codec": "H264"] as [String: Any])
            let r = rooms[k.room] ?? Room()
            rooms[k.room] = r
            json(k, 11, ["user_ids": r.clients.map { String($0.user) }])
            for o in r.clients { json(o, 11, ["user_ids": [String(k.user)]]); json(k, 5, ["user_id": String(o.user), "ssrc": Int(o.ssrc), "speaking": 1]); if let v = o.video { json(k, 12, v) } }
            r.clients.append(k)
            binary(k, 25, Data().vector(r.key.publicKey.x963Representation).u16(1).vector(Data("server".utf8)))
        case 3: json(k, 6, ["t": d["t"].int ?? 0])
        case 5: for o in others(k) { json(o, 5, ["user_id": String(k.user), "ssrc": Int(k.ssrc), "speaking": d["speaking"].int ?? 0]) }
        case 12:
            var v: [String: Any] = ["user_id": String(k.user), "audio_ssrc": Int(k.ssrc), "video_ssrc": d["video_ssrc"].int ?? 0, "rtx_ssrc": d["rtx_ssrc"].int ?? 0]
            v["streams"] = d["streams"].map { ["type": "video", "rid": "100", "quality": 100, "ssrc": $0["ssrc"].int ?? 0, "rtx_ssrc": $0["rtx_ssrc"].int ?? 0, "active": true] as [String: Any] }
            k.video = (d["video_ssrc"].int ?? 0) == 0 ? nil : v
            for o in others(k) { json(o, 12, v) }
        case 15:
            k.wants = [:]
            d.forEachMember { k.wants[$0] = $1.int }
        case 23:
            guard let r = rooms[k.room], d["transition_id"].int == r.transition else { return }
            r.ready.insert(k.user)
            if r.clients.allSatisfy({ !$0.member || r.ready.contains($0.user) }) { for o in r.clients where o.member { json(o, 22, ["transition_id": r.transition]) }; r.busy = false; rekey(r) }
        default: break
        }
    }

    private func others(_ k: Client) -> [Client] { rooms[k.room]?.clients.filter { $0 !== k } ?? [] }

    // MARK: Keys

    private func proposal(_ r: Room, _ room: Snowflake, _ body: Data) -> Data {
        let framed = Data().u16(1).u16(1).vector(Data().u64(room)).u64(r.epoch).u8(2).u32(0).vector(Data()).u8(2) + body
        return framed.vector(try! MLS.sign(r.key, "FramedContentTBS", framed))
    }

    private var waiting: [ObjectIdentifier: (adds: [Client], removes: [Snowflake])] = [:]

    /// Brings the group in line with who's here.
    private func rekey(_ r: Room) {
        guard !r.busy, let id = rooms.first(where: { $0.value === r })?.key else { return }
        let present = r.clients.filter { $0.package != nil }
        if r.leaves.allSatisfy({ $0 == nil }) || r.epoch == 0 {
            guard let first = present.first else { return }
            r.leaves = [first.user]
            r.epoch = 0
            // Keys can arrive in another order than people do, so start over with who's in.
            for o in r.clients { o.member = false }
            first.member = true
        }
        let adds = present.filter { !$0.member }, removes = r.leaves.compactMap { $0 }.filter { u in !present.contains { $0.user == u } }
        guard !adds.isEmpty || !removes.isEmpty else { return }
        r.busy = true
        waiting[ObjectIdentifier(r)] = (adds, removes)
        let list = removes.map { u in proposal(r, id, Data().u16(3).u32(UInt32(r.leaves.firstIndex(of: u)!))) } + adds.map { proposal(r, id, Data().u16(1) + $0.package!.dropFirst(4)) }
        for o in present where o.member { binary(o, 27, Data([0]).vector(list.reduce(Data(), +))) }
    }

    private func binary(_ k: Client, _ d: Data) {
        guard let r = rooms[k.room], let op = d.first else { return }
        let body = Data(d.dropFirst())
        switch op {
        case 26: k.package = body; rekey(r)
        case 28:
            // The first commit wins.
            guard let (adds, removes) = waiting.removeValue(forKey: ObjectIdentifier(r)) else { return }
            var reader = MLS.Reader(body)
            guard (try? MLS.Message(&reader)) != nil else { return }
            let commit = reader.since(0), welcome = reader.rest
            r.transition += 1
            r.ready = []
            let id = Data().u16(UInt16(r.transition))
            for u in removes { if let i = r.leaves.firstIndex(of: u) { r.leaves[i] = nil } }
            for o in r.clients where o.member { binary(o, 29, id + commit) }
            for a in adds {
                a.member = true
                if let i = r.leaves.firstIndex(of: nil) { r.leaves[i] = a.user } else { r.leaves.append(a.user) }
                binary(a, 30, id + welcome)
            }
            r.epoch += 1
        default: break
        }
    }

    // MARK: Media

    private func datagram() {
        var b = [UInt8](repeating: 0, count: 2048), from = sockaddr_storage(), n = socklen_t(MemoryLayout<sockaddr_storage>.size)
        while true {
            let k = withUnsafeMutablePointer(to: &from) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &b, b.count, MSG_DONTWAIT, $0, &n) } }
            guard k > 8 else { return }
            let d = Data(b[0..<k])
            func number(_ i: Int) -> UInt32 { d[i..<i + 4].reduce(0) { $0 << 8 | UInt32($1) } }
            if d[0] == 0, d[1] == 1 {
                guard let c = clients.first(where: { $0.ssrc == number(4) }) else { continue }
                c.address = from; c.length = n
                let port = withUnsafePointer(to: &from) { $0.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt16(bigEndian: $0.pointee.sin_port) } }
                put(c, Data([0, 2, 0, 70]).u32(c.ssrc) + Data("127.0.0.1".utf8) + Data(count: 55) + Data().u16(port))
                continue
            }
            guard d[0] >> 6 == 2 else { continue }
            if (200...206).contains(d[1]) {
                // Feedback goes to whoever sent the picture.
                guard let c = clients.first(where: { $0.ssrc == number(4) }), let body = c.cipher.open(d, header: 8), body.count >= 4 else { continue }
                let about = body[0..<4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
                if let o = others(c).first(where: { $0.ssrc + 1 == about }) { put(o, o.cipher.seal(d[0..<8], body)) }
                continue
            }
            let ssrc = number(8)
            guard let c = clients.first(where: { ($0.ssrc...$0.ssrc + 2).contains(ssrc) }) else { continue }
            let header = 12 + (d[0] & 0x10 != 0 ? 4 : 0)
            guard let body = c.cipher.open(d, header: header) else { print("server: bad packet"); continue }
            passed += 1
            if lossy, ssrc != c.ssrc, passed % 10 == 0 { continue }
            for o in others(c) where ssrc == c.ssrc || (o.wants[String(c.ssrc + 1)] ?? 0) > 0 { put(o, o.cipher.seal(d[0..<header], body)) }
        }
    }

    private func put(_ c: Client, _ d: Data) {
        guard var a = c.address else { return }
        d.withUnsafeBytes { p in _ = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(fd, p.baseAddress, d.count, 0, $0, c.length) } } }
    }
}

/// Somebody to talk to: hums, and shows a moving picture.
final class TestGuest {
    let rtc: RTC
    let audio = Audio()
    let encoder = VideoEncoder(fps: 15, bitrate: 1_000_000)
    private var timer: DispatchSourceTimer?
    private(set) var isPrivate = false, code: String?
    private(set) var frames = 0

    init(_ user: Snowflake, channel: Snowflake, group: Snowflake? = nil, port: UInt16, video: Bool, sound: Bool = true) {
        rtc = RTC(.init(server: channel, channel: channel, group: group ?? channel, user: user, session: "s", token: "t", endpoint: "localhost:\(port)"), signer: .init())
        rtc.onPrivacy = { [weak self] p, c in self?.isPrivate = p; self?.code = c }
        rtc.onAudio = { [weak self] u, p, s, _ in self?.audio.receive(u, p, s) }
        rtc.onState = { [weak self] s in
            guard let self, s == .connected else { return }
            if sound { self.audio.onPacket = { [weak self] p in self?.rtc.send(audio: p) }; self.audio.startTest() }
            if video { self.rtc.setVideo(true, width: 640, height: 360, fps: 15, bitrate: 1_000_000); self.draw() }
        }
        rtc.onKeyframeWanted = { [weak self] in self?.encoder.keyframe() }
        encoder.onFrame = { [weak self] f, t in self?.rtc.send(video: f, time: t) }
        rtc.start()
    }

    private func draw() {
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "drawing"))
        t.schedule(deadline: .now(), repeating: 1.0 / 15)
        t.setEventHandler { [weak self] in
            guard let self else { return }
            var b: CVPixelBuffer?
            CVPixelBufferCreate(nil, 640, 360, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &b)
            guard let b else { return }
            CVPixelBufferLockBaseAddress(b, [])
            let c = CGContext(data: CVPixelBufferGetBaseAddress(b), width: 640, height: 360, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(b), space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
            c.setFillColor(CGColor(red: 0.1, green: 0.25, blue: 0.3, alpha: 1))
            c.fill(CGRect(x: 0, y: 0, width: 640, height: 360))
            for i in 0..<6 {
                c.setFillColor(CGColor(red: 0.95, green: 0.4 + Double(i) * 0.1, blue: 0.3, alpha: 1))
                let a = Double(self.frames) / 15 + Double(i)
                c.fillEllipse(in: CGRect(x: 290 + cos(a) * 200, y: 150 + sin(a * 1.3) * 110, width: 60, height: 60))
            }
            CVPixelBufferUnlockBaseAddress(b, [])
            self.frames += 1
            self.encoder.encode(b, CMTime(value: Int64(self.frames), timescale: 15))
        }
        t.resume()
        timer = t
    }

    func stop() { timer?.cancel(); audio.stop(); rtc.stop() }
}
#endif
