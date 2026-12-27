// mockcord: a small fake Discord server for developing and benchmarking Macord offline.
//
//   swift run mockcord [port] [servers] [channels per server]
//   MACORD_MOCK=localhost:8787 open Macord.app
//
// It speaks enough of the REST API and gateway for the whole UI to work, with made-up people and
// servers. The default size is a deliberately heavy account.
import AppKit
import AVFoundation
import CryptoKit
import Network
import zlib

setvbuf(stdout, nil, _IOLBF, 0)
let port = UInt16(CommandLine.arguments.dropFirst().first ?? "") ?? 8787
let serverCount = Int(CommandLine.arguments.dropFirst(2).first ?? "") ?? 100
let channelCount = Int(CommandLine.arguments.dropFirst(3).first ?? "") ?? 80

// MARK: World

struct Random { var s: UInt64; mutating func next(_ n: Int) -> Int { s = s &* 6364136223846793005 &+ 1442695040888963407; return Int((s >> 33) % UInt64(n)) } }
var rng = Random(s: 42)
func pick<T>(_ a: [T]) -> T { a[rng.next(a.count)] }
func hash(_ i: Int) -> String { String(format: "%016x%016x", i &* 0x9E3779B97F4A7C1 & Int.max, i &* 0x51A2B3C4D5E6F71 & Int.max) }
let epoch = 1_420_070_400_000.0
func snowflake(_ secondsAgo: Double, _ salt: Int = 0) -> UInt64 { UInt64(Date().timeIntervalSince1970 * 1000 - secondsAgo * 1000 - epoch) << 22 | UInt64(salt & 0x3FFFFF) }
func iso(_ d: Date) -> String { ISO8601DateFormatter.string(from: d, timeZone: .gmt, formatOptions: [.withInternetDateTime, .withFractionalSeconds]).replacingOccurrences(of: "Z", with: "000+00:00") }
func date(_ id: UInt64) -> Date { Date(timeIntervalSince1970: (Double(id >> 22) + epoch) / 1000) }

typealias Object = [String: Any]
let firstNames = ["Mira", "Joris", "Ines", "Tobias", "Yuki", "Amara", "Leo", "Sanne", "Omar", "Freya", "Ruben", "Noor", "Elias", "Lotte", "Kai", "Zofia", "Mateo", "Wren", "Ada", "Felix"]
let handles = ["pixel", "moss", "kernel", "latte", "orbit", "fjord", "comet", "velvet", "static", "maple", "cobalt", "juniper"]
var users: [Object] = (0..<400).map { i in
    let first = firstNames[i % firstNames.count]
    return ["id": String(200_000_000_000_000_000 + i * 4_194_304_01), "username": "\(first.lowercased()).\(pick(handles))\(i)", "global_name": i < 20 ? first : "\(first) \(pick(handles).capitalized)",
            "avatar": i % 7 == 3 ? NSNull() : hash(i + 1) as Any, "discriminator": "0", "public_flags": i % 31 == 30 ? 65536 : 0, "bot": i % 31 == 30]
}
let me = users[0]
let myID = me["id"] as! String
func uid(_ i: Int) -> String { users[i % users.count]["id"] as! String }

let serverNames = ["Harbour Lab", "Night Owls", "Trail Runners", "Synth Garage", "Board Game Attic", "Rust & Coffee", "Film Club", "Rooftop Garden", "Orbital Mechanics", "Pottery Corner", "Code & Croissants", "Map Makers", "Tiny Kernels", "Retro Radio", "Language Exchange"]
let channelNames = ["general", "introductions", "show-and-tell", "help", "☕️-off-topic", "music", "photos", "events", "releases", "bug-reports", "design", "reading-list", "recipes", "jobs", "pets", "random"]
let voiceNames = ["Lounge", "Focus room", "Pair programming", "Late night"]

var guilds: [Object] = []
var channelGuild: [String: String] = [:]
var channelInfo: [String: Object] = [:]
var readStates: [Object] = []
for g in 0..<serverCount {
    let gid = String(300_000_000_000_000_000 + g * 50_000_000_000)
    var channels: [Object] = []
    var roles: [Object] = [["id": gid, "name": "@everyone", "color": 0, "position": 0, "permissions": "1071698660929", "hoist": false, "mentionable": false, "managed": false]]
    let palette = [0x5AC8FA, 0xFF9F0A, 0x30D158, 0xFF375F, 0xBF5AF2, 0xFFD60A, 0x64D2FF, 0xAC8E68]
    for r in 1...12 { roles.append(["id": String(UInt64(gid)! + UInt64(r)), "name": ["Crew", "Moderators", "Regulars", "Helpers", "Artists", "Early birds", "Night shift", "Speakers", "Guests", "Builders", "Musicians", "Bots"][r - 1], "color": palette[r % 8], "position": 13 - r, "permissions": r == 1 ? "8" : "0", "hoist": r < 4, "mentionable": true, "managed": false]) }
    let categories = max(1, channelCount / 12)
    for c in 0..<categories {
        let cat = String(UInt64(gid)! + UInt64(1000 + c * 100))
        channels.append(["id": cat, "type": 4, "name": ["Welcome", "Community", "Projects", "Media", "Voice", "Archive", "Staff"][c % 7], "position": c, "permission_overwrites": [Any]()])
        for k in 0..<11 {
            let id = String(UInt64(cat)! + UInt64(k + 1))
            let voice = k >= 9, forum = k == 8
            let last = snowflake(Double(rng.next(400_000)), k)
            let topic = channelNames[(c * 9 + k) % channelNames.count]
            let type = voice ? (k == 10 && c == 1 ? 13 : 2) : forum ? 15 : k == 7 ? 5 : 0
            let name: String = voice ? voiceNames[(c + k) % 4] : forum ? "ideas" : topic
            var channel: Object = ["id": id, "type": type, "name": name, "position": k, "parent_id": cat, "nsfw": false, "rate_limit_per_user": k == 5 ? 10 : 0]
            channel["topic"] = "Everything about \(topic). Be kind, stay curious, and use threads for longer conversations."
            channel["last_message_id"] = voice ? NSNull() : String(last)
            channel["permission_overwrites"] = (0..<4).map { (r: Int) -> Object in ["id": String(UInt64(gid)! + UInt64(r + 1)), "type": 0, "allow": "0", "deny": "0"] }
            if forum { channel["available_tags"] = [["id": "\(id)1", "name": "Accepted", "emoji_name": "✅"], ["id": "\(id)2", "name": "Question", "emoji_name": "❓"]] }
            channels.append(channel)
            channelGuild[id] = gid
            channelInfo[id] = channels.last!
            if !voice { readStates.append(["id": id, "last_message_id": rng.next(6) == 0 ? String(last - 1) : String(last), "mention_count": rng.next(90) == 0 ? rng.next(4) + 1 : 0]) }
        }
    }
    var guild: Object = ["id": gid, "large": true, "data_mode": "full", "channels": channels, "roles": roles]
    guild["joined_at"] = iso(Date(timeIntervalSinceNow: -4e7))
    guild["member_count"] = 1200 + rng.next(9000)
    guild["premium_subscription_count"] = rng.next(20)
    for key in ["threads", "stickers", "guild_scheduled_events", "stage_instances"] { guild[key] = [Any]() }
    guild["emojis"] = (0..<60).map { (e: Int) -> Object in
        ["id": String(UInt64(gid)! + UInt64(50_000 + e)), "name": "\(pick(handles))_\(e)", "animated": e % 9 == 8, "available": true, "roles": [Any](), "managed": false]
    }
    let title: String = g < 15 ? serverNames[g] : "\(serverNames[g % 15]) \(g / 15 + 1)"
    var properties: Object = ["id": gid, "name": title, "default_message_notifications": 1, "features": [Any](), "premium_tier": 1]
    properties["icon"] = g % 6 == 5 ? NSNull() : hash(1000 + g)
    properties["owner_id"] = g == 0 ? myID : uid(g + 1)
    guild["properties"] = properties
    guilds.append(guild)
}
let dms: [Object] = (1...30).map { (i: Int) -> Object in
    let id = String(400_000_000_000_000_000 + i * 1000)
    let last = snowflake(Double(i * i) * 1500, i)
    let isGroup = i % 9 == 4
    let recipients: [String] = isGroup ? [uid(i), uid(i + 1), uid(i + 2)] : [uid(i)]
    let info: Object = ["id": id, "type": isGroup ? 3 : 1, "recipient_ids": recipients, "last_message_id": String(last), "name": NSNull()]
    channelInfo[id] = info
    readStates.append(["id": id, "last_message_id": i == 2 ? String(last - 1) : String(last), "mention_count": i == 2 ? 2 : 0])
    return info
}

let lines = [
    "Morning! Anyone around for a quick look at the new build?",
    "I pushed a fix for that last night, should be **much** faster now.",
    "The trick is to only redraw what changed:\n```swift\nfunc update(_ rows: IndexSet) {\n    for row in rows where isVisible(row) {\n        view(at: row).needsDisplay = true\n    }\n}\n```",
    "lol same 😄", "That's *exactly* what I was thinking.", "Does `--release` change anything for you?",
    "Here's the write-up: https://example.com/notes/efficiency", "> only load what you can see\nThis should be printed on a mug.",
    "Taking the train tomorrow, so I'll be offline until noon.", "👍", "Can someone review the layout? I'm not sure about the spacing on small windows.",
    "Three things left:\n1. Finish the icon\n2. Write the docs\n3. Celebrate", "Thanks everyone, that call was really useful.",
    "||It was the cat the whole time||", "# Big news\nWe're meeting on Friday!\n-# bring snacks", "I measured it twice: 48 MB. ~~I didn't believe it either.~~",
    "Hey <@\(uid(3))>, could you check <#\(300_000_000_000_000_000 + 1001)> when you have a minute?", "The event starts <t:\(Int(Date().timeIntervalSince1970) + 7200):R>.",
]
var history: [String: [Object]] = [:]
let lock = NSLock()

func message(_ channel: String, _ i: Int, _ ago: Double, author: Int? = nil) -> Object {
    let id = snowflake(ago, i)
    let speaker: Int = author ?? (abs(channel.hashValue) % 40 + (i / 3) * 7 % 12) % 40
    let text = lines[(i * 7 + 3) % lines.count]
    var m: Object = ["id": String(id), "channel_id": channel, "author": users[speaker], "content": text, "timestamp": iso(date(id)), "type": 0, "flags": 0]
    m["edited_timestamp"] = i % 17 == 5 ? iso(Date()) : NSNull()
    for key in ["tts", "mention_everyone", "pinned"] { m[key] = false }
    for key in ["mentions", "mention_roles", "attachments", "embeds", "components"] { m[key] = [Any]() }
    if text.contains("<@\(uid(3))") { m["mentions"] = [users[3]] }
    if i % 11 == 4 {
        let fire: Object = ["emoji": ["id": NSNull(), "name": "🔥"] as Object, "count": 4, "me": false]
        let eyes: Object = ["emoji": ["id": NSNull(), "name": "👀"] as Object, "count": 2, "me": true]
        m["reactions"] = [fire, eyes]
    }
    if i % 13 == 6 {
        let w = [1600, 1200, 900][i % 3], h = [900, 1200, 1400][i % 3]
        let url = "http://localhost:\(port)/cdn/attachments/\(i).png?w=\(w)&h=\(h)"
        m["attachments"] = [["id": String(id + 1), "filename": "photo-\(i).png", "size": 2_400_000, "url": url, "proxy_url": url, "width": w, "height": h, "content_type": "image/png"] as Object]
        m["content"] = "Look at this view"
    }
    if i % 29 == 9 {
        let url = "http://localhost:\(port)/cdn/file.pdf"
        m["attachments"] = [["id": String(id + 1), "filename": "release-notes.pdf", "size": 184_320, "url": url, "proxy_url": url, "content_type": "application/pdf"] as Object]
    }
    if i % 23 == 8 {
        var embed: Object = ["type": "rich", "title": "Build finished", "url": "https://example.com/build", "description": "All **214** checks passed in 3 minutes.", "color": 0x30D158]
        embed["author"] = ["name": "Pipeline"]
        embed["footer"] = ["text": "Harbour Lab"]
        embed["fields"] = [["name": "Branch", "value": "`main`", "inline": true] as Object, ["name": "Size", "value": "1.9 MB", "inline": true] as Object]
        m["embeds"] = [embed]
    }
    if i % 31 == 12 {
        let a: Object = ["answer_id": 1, "poll_media": ["text": "The harbour", "emoji": ["id": NSNull(), "name": "⛵️"] as Object] as Object]
        let b: Object = ["answer_id": 2, "poll_media": ["text": "Rooftop garden", "emoji": ["id": NSNull(), "name": "🌿"] as Object] as Object]
        let counts: [Object] = [["id": 1, "count": 5, "me_voted": false], ["id": 2, "count": 8, "me_voted": true]]
        var poll: Object = ["question": ["text": "Where should we meet?"], "answers": [a, b], "allow_multiselect": false]
        poll["expiry"] = iso(Date(timeIntervalSinceNow: 86400))
        poll["results"] = ["is_finalized": false, "answer_counts": counts] as Object
        m["poll"] = poll
        m["content"] = ""
    }
    return m
}

func messages(_ channel: String) -> [Object] {
    lock.lock(); defer { lock.unlock() }
    if let h = history[channel] { return h }
    var list: [Object] = []
    var ago = 60.0
    for i in 0..<400 {
        var m = message(channel, i, ago)
        if i % 9 == 2, let r = list.last { m["type"] = 19; m["message_reference"] = ["message_id": r["id"]!, "channel_id": channel]; m["referenced_message"] = nil }
        list.append(m)
        ago += i % 3 == 0 ? 1900 : 45
    }
    // Newest first; replies point at the older neighbour.
    for i in 0..<list.count - 1 where (list[i]["type"] as! Int) == 19 { var r = list[i + 1]; r["referenced_message"] = nil; list[i]["message_reference"] = ["message_id": r["id"]!, "channel_id": channel]; list[i]["referenced_message"] = r }
    history[channel] = list
    return list
}

func member(_ i: Int, _ gid: String) -> Object {
    let offset: Int = i % 5 == 0 ? 1 : i % 9 + 3
    var activities: [Object] = []
    if i % 4 == 0 { activities = [["name": "Custom Status", "type": 4, "state": "in the garden"]] } else if i % 6 == 1 { activities = [["name": "Chess", "type": 0]] }
    let status: String = i % 3 == 0 ? "idle" : i % 7 == 0 ? "dnd" : "online"
    var m: Object = ["user": users[i], "roles": [String(UInt64(gid)! + UInt64(offset))], "nick": NSNull(), "avatar": NSNull(), "premium_since": NSNull(), "deaf": false, "mute": false]
    m["joined_at"] = iso(Date(timeIntervalSinceNow: -3e7))
    m["presence"] = ["user": ["id": uid(i)], "status": status, "activities": activities, "client_status": ["desktop": "online"]] as Object
    return m
}

func voiceState(_ i: Int, _ channel: String) -> Object { ["user_id": uid(i), "channel_id": channel, "session_id": "s\(i)", "self_mute": i % 2 == 0, "self_deaf": false, "mute": false, "deaf": false, "self_video": false, "suppress": false, "self_stream": i == 6] }

/// One speaker, one raised hand and four listeners.
let stageCrowd: [Object] = (9...14).map { (i: Int) -> Object in
    var v = voiceState(i, "300000000000001111")
    v["suppress"] = i > 9
    if i == 10 { v["request_to_speak_timestamp"] = iso(Date()) }
    return v
}

func ready() -> Object {
    var o: Object = ["v": 9, "user": me, "users": users, "session_id": "mock", "session_type": "normal", "resume_gateway_url": "ws://localhost:\(port)/gateway"]
    o["guilds"] = guilds
    o["private_channels"] = dms
    let joined = iso(Date(timeIntervalSinceNow: -4e7))
    o["merged_members"] = guilds.map { (g: Object) -> [Object] in [["user_id": myID, "roles": [String(UInt64(g["id"] as! String)! + 3)], "joined_at": joined]] }
    o["relationships"] = (1...40).map { (i: Int) -> Object in ["id": uid(i), "user_id": uid(i), "type": i == 39 ? 3 : i == 40 ? 4 : i == 38 ? 2 : 1, "nickname": NSNull()] }
    o["read_state"] = ["entries": readStates, "partial": false, "version": 1] as Object
    o["user_guild_settings"] = ["entries": [Any](), "partial": false, "version": 1] as Object
    o["user_settings_proto"] = ""
    // Experiment data is a large part of the real payload, and Macord should skip straight over it.
    o["experiments"] = (0..<4000).map { [$0 * 7919, 0, 1, -1, 0] }
    o["guild_experiments"] = (0..<3000).map { (i: Int) -> [Any] in
        let override: [Any] = [1183251248, [String(300_000_000_000_000_000 + i)]]
        return [i * 104729, NSNull(), 1, [[[3, [["s": 0, "e": 5000]]] as [Any], [1604612045, [override]] as [Any]]]]
    }
    return o
}

func supplemental() -> Object {
    let voice = guilds.enumerated().map { (g: Int, o: Object) -> Object in
        let room = String(UInt64(o["id"] as! String)! + 1010)
        return ["id": o["id"]!, "voice_states": (g < 6 ? (5...8).map { voiceState($0, room) } : [Object]()) + (g == 0 ? stageCrowd : [])]
    }
    let members = guilds.map { (g: Object) -> [Object] in
        (1...12).map { (i: Int) -> Object in
            var m = member(i, g["id"] as! String)
            m["user_id"] = uid(i); m["user"] = nil; m["presence"] = nil
            return m
        }
    }
    let friends = (1...25).map { (i: Int) -> Object in
        let activities: [Object] = i % 5 == 1 ? [["name": "Chess", "type": 0, "details": "Ranked"]] : []
        return ["user_id": uid(i), "status": i % 4 == 0 ? "idle" : "online", "activities": activities, "client_status": ["desktop": "online"]]
    }
    return ["guilds": voice, "merged_members": members, "merged_presences": ["friends": friends, "guilds": guilds.map { _ in [Object]() }] as Object, "lazy_private_channels": [Object]()]
}

// MARK: Pictures

func picture(_ seed: String, _ w: Int, _ h: Int, round: Bool = false) -> Data {
    let n = abs(seed.utf8.reduce(5381) { ($0 &* 33) ^ Int($1) })
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)!
    let hue = Double(n % 360) / 360
    let colors = [NSColor(hue: hue, saturation: 0.55, brightness: 0.95, alpha: 1).cgColor, NSColor(hue: (hue + 0.12).truncatingRemainder(dividingBy: 1), saturation: 0.75, brightness: 0.6, alpha: 1).cgColor]
    c.drawLinearGradient(CGGradient(colorsSpace: nil, colors: colors as CFArray, locations: [0, 1])!, start: .zero, end: CGPoint(x: w, y: h), options: [])
    c.setFillColor(CGColor(gray: 1, alpha: 0.25))
    for i in 0..<5 { let r = Double(w) * (0.1 + Double((n >> i) % 7) / 20); c.fillEllipse(in: CGRect(x: Double((n >> (i * 3)) % max(w, 1)), y: Double((n >> (i * 2 + 1)) % max(h, 1)), width: r, height: r)) }
    let d = NSMutableData()
    let dest = CGImageDestinationCreateWithData(d, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, c.makeImage()!, nil)
    CGImageDestinationFinalize(dest)
    return d as Data
}

// MARK: Server

var sent = 5000

/// Signing in with a QR code: plays Discord and the phone. It scans and confirms by itself, asks for a captcha
/// the first time, hangs up like Discord does, and only gives a login to who repeats the request correctly.
final class Phone {
    private static var key: SecKey?
    private let link: Connection
    private let nonce = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
    init(_ c: Connection) { link = c; c.text(["op": "hello", "timeout_ms": 120000, "heartbeat_interval": 41250]) }

    private static func seal(_ d: Data) -> String { (SecKeyCreateEncryptedData(key!, .rsaEncryptionOAEPSHA256, d as CFData, nil)! as Data).base64EncodedString() }
    private static func url64(_ d: Data) -> String { d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }

    func received(_ j: Object) {
        switch j["op"] as? String {
        case "init":
            let spki = Data(base64Encoded: j["encoded_public_key"] as! String)!
            Phone.key = SecKeyCreateWithData(spki.dropFirst(24) as CFData, [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic] as CFDictionary, nil)
            print("phone: a code, key \(Phone.url64(Data(SHA256.hash(data: spki))).prefix(6))")
            fingerprint = Phone.url64(Data(SHA256.hash(data: spki)))
            link.text(["op": "nonce_proof", "encrypted_nonce": Phone.seal(nonce)])
        case "nonce_proof":
            guard j["nonce"] as? String == Phone.url64(nonce) else { print("phone: WRONG nonce"); link.close(4000); return }
            link.text(["op": "pending_remote_init", "fingerprint": fingerprint])
            after(1) { $0.link.text(["op": "pending_ticket", "encrypted_user_payload": Phone.seal(Data("1:0:0:mock".utf8))]) }
            after(2) { $0.link.text(["op": "pending_login", "ticket": "ticket"]) }
            after(2.1) { $0.link.close(1000) }
        default: break
        }
    }
    private var fingerprint = ""
    private func after(_ s: Double, _ f: @escaping (Phone) -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + s) { f(self) } }

    static func login(_ h: [String: String], _ body: Object) -> (Int, Object) {
        let me = (h["x-super-properties"].flatMap { Data(base64Encoded: $0) }.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? Object)?["browser"] as? String ?? "nobody"
        guard body["ticket"] as? String == "ticket" else { return (400, ["message": "wrong ticket"]) }
        let ok = h["x-captcha-key"] == "mock site a+/=<b>" && h["x-captcha-session-id"] == "session" && h["x-captcha-rqtoken"] == "rqtoken"
        print("phone: login for \(me), \(h["user-agent"] ?? "?"), captcha \(h["x-captcha-key"] == nil ? "missing" : ok ? "right" : "WRONG")")
        if ok { return (200, ["encrypted_token": seal(Data("mock-login".utf8))]) }
        return (400, ["captcha_key": ["captcha-required"], "captcha_service": "hcaptcha", "captcha_sitekey": "site", "captcha_session_id": "session", "captcha_rqdata": "a+/=<b>", "captcha_rqtoken": "rqtoken"])
    }
}

/// Two seconds of moving colour, as MP4, for GIFs.
private var made: Data?
func clip() -> Data {
    if let made { return made }
    let u = FileManager.default.temporaryDirectory.appendingPathComponent("mockcord.mp4")
    try? FileManager.default.removeItem(at: u)
    let w = try! AVAssetWriter(url: u, fileType: .mp4)
    w.shouldOptimizeForNetworkUse = true
    let i = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 214])
    let a = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: i, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 214])
    w.add(i)
    w.startWriting()
    w.startSession(atSourceTime: .zero)
    for f in 0..<40 {
        while !i.isReadyForMoreMediaData { usleep(1000) }
        var b: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, a.pixelBufferPool!, &b)
        CVPixelBufferLockBaseAddress(b!, [])
        let g = CGContext(data: CVPixelBufferGetBaseAddress(b!), width: 320, height: 214, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(b!), space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        g.setFillColor(CGColor(red: 0.15, green: 0.4, blue: 0.45, alpha: 1)); g.fill(CGRect(x: 0, y: 0, width: 320, height: 214))
        g.setFillColor(CGColor(red: 1, green: 0.65, blue: 0.4, alpha: 1)); g.fillEllipse(in: CGRect(x: CGFloat(f) * 6, y: 70, width: 70, height: 70))
        CVPixelBufferUnlockBaseAddress(b!, [])
        a.append(b!, withPresentationTime: CMTime(value: CMTimeValue(f), timescale: 20))
    }
    i.markAsFinished()
    let done = DispatchSemaphore(value: 0)
    w.finishWriting { done.signal() }
    done.wait()
    made = try! Data(contentsOf: u)
    return made!
}

final class Connection {
    let c: NWConnection
    var buffer = Data()
    var isSocket = false
    var deflater = z_stream()
    var sequence = 0
    static var sockets: [ObjectIdentifier: Connection] = [:]

    init(_ c: NWConnection) { self.c = c }

    func start() { c.start(queue: .main); read() }

    func read() {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, done, error in
            if let data { self.buffer.append(data); self.isSocket ? self.frames() : self.http() }
            if done || error != nil { Connection.sockets[ObjectIdentifier(self)] = nil; self.c.cancel(); return }
            self.read()
        }
    }

    func http() {
        guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else { return }
        let head = String(decoding: buffer[buffer.startIndex..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        var headers: [String: String] = [:]
        for l in head.dropFirst() { if let i = l.firstIndex(of: ":") { headers[l[..<i].lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces) } }
        let length = Int(headers["content-length"] ?? "") ?? 0
        guard buffer.distance(from: end.upperBound, to: buffer.endIndex) >= length else { return }
        let body = buffer.subdata(in: end.upperBound..<buffer.index(end.upperBound, offsetBy: length))
        buffer = Data(buffer[buffer.index(end.upperBound, offsetBy: length)...])
        let first = head[0].split(separator: " ").map(String.init)
        if let key = headers["sec-websocket-key"] {
            let accept = Data(Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))).base64EncodedString()
            c.send(content: Data("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept)\r\n\r\n".utf8), completion: .idempotent)
            isSocket = true
            deflateInit_(&deflater, 6, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
            Connection.sockets[ObjectIdentifier(self)] = self
            if first[1].hasPrefix("/remote-auth") { phone = Phone(self); return }
            send(op: 10, ["heartbeat_interval": 41250])
            return
        }
        let url = URLComponents(string: first[1])!
        var query: [String: String] = [:]
        url.queryItems?.forEach { query[$0.name] = $0.value }
        if url.path.hasSuffix("/remote-auth/login") {
            let (status, answer) = Phone.login(headers, (try? JSONSerialization.jsonObject(with: body)) as? Object ?? [:])
            let data = try! JSONSerialization.data(withJSONObject: answer)
            c.send(content: Data("HTTP/1.1 \(status) OK\r\nContent-Type: application/json\r\nContent-Length: \(data.count)\r\n\r\n".utf8) + data, completion: .idempotent)
            return
        }
        if url.path.hasSuffix(".mp4") {
            // Players ask for pieces.
            let all = clip(), r = (headers["range"] ?? "bytes=0-").dropFirst(6).split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
            let a = r.first.flatMap { $0 } ?? 0, b = min(r.count > 1 ? r[1] ?? all.count - 1 : all.count - 1, all.count - 1), part = all.subdata(in: a..<b + 1)
            c.send(content: Data("HTTP/1.1 206 Partial\r\nContent-Type: video/mp4\r\nAccept-Ranges: bytes\r\nContent-Range: bytes \(a)-\(b)/\(all.count)\r\nContent-Length: \(part.count)\r\n\r\n".utf8) + part, completion: .idempotent)
            return
        }
        let (status, data, type) = route(first[0], url.path, query, (try? JSONSerialization.jsonObject(with: body)) as? Object ?? [:])
        c.send(content: Data("HTTP/1.1 \(status) OK\r\nContent-Type: \(type)\r\nContent-Length: \(data.count)\r\n\r\n".utf8) + data, completion: .idempotent)
        if !buffer.isEmpty { self.http() }
    }

    func frames() {
        while buffer.count >= 2 {
            let b = [UInt8](buffer.prefix(14))
            var length = Int(b[1] & 0x7F), offset = 2
            if length == 126 { guard b.count >= 4 else { return }; length = Int(b[2]) << 8 | Int(b[3]); offset = 4 } else if length == 127 { guard b.count >= 10 else { return }; length = b[2..<10].reduce(0) { $0 << 8 | Int($1) }; offset = 10 }
            let masked = b[1] & 0x80 != 0
            let total = offset + (masked ? 4 : 0) + length
            guard buffer.count >= total else { return }
            let all = [UInt8](buffer.prefix(total))
            buffer = Data(buffer.dropFirst(total))
            var payload = Array(all[(offset + (masked ? 4 : 0))...])
            if masked { for i in payload.indices { payload[i] ^= all[offset + i % 4] } }
            switch b[0] & 0x0F {
            case 1: if let j = (try? JSONSerialization.jsonObject(with: Data(payload))) as? Object { if let phone { phone.received(j) } else { received(j) } }
            case 8: c.cancel(); Connection.sockets[ObjectIdentifier(self)] = nil; return
            default: break
            }
        }
    }

    private static var renewed = false
    private var listed: [String: [[Int]]] = [:]
    private var phone: Phone?

    func text(_ d: Object) {
        let j = [UInt8](try! JSONSerialization.data(withJSONObject: d))
        c.send(content: Data([0x81] + (j.count < 126 ? [UInt8(j.count)] : [126, UInt8(j.count >> 8), UInt8(j.count & 255)]) + j), completion: .idempotent)
    }

    func close(_ code: Int) {
        c.send(content: Data([0x88, 2, UInt8(code >> 8), UInt8(code & 255)]), completion: .idempotent)
        Connection.sockets[ObjectIdentifier(self)] = nil
    }

    func send(op: Int, _ d: Any, event: String? = nil) {
        if event != nil { sequence += 1 }
        let json = try! JSONSerialization.data(withJSONObject: ["op": op, "d": d, "s": event == nil ? NSNull() : sequence as Any, "t": event as Any? ?? NSNull()])
        var out = Data(count: json.count + 1024)
        var written = 0
        json.withUnsafeBytes { i in out.withUnsafeMutableBytes { o in
            deflater.next_in = UnsafeMutablePointer(mutating: i.bindMemory(to: UInt8.self).baseAddress!)
            deflater.avail_in = uInt(i.count)
            deflater.next_out = o.bindMemory(to: UInt8.self).baseAddress!
            deflater.avail_out = uInt(o.count)
            deflate(&deflater, Z_SYNC_FLUSH)
            written = o.count - Int(deflater.avail_out)
        } }
        if event == "READY" { print("READY is \(json.count / 1024) KB, \(written / 1024) KB compressed") }
        var header: [UInt8] = [0x82]
        if written < 126 { header.append(UInt8(written)) } else if written < 65536 { header += [126, UInt8(written >> 8), UInt8(written & 255)] } else { header.append(127); for k in (0..<8).reversed() { header.append(UInt8(written >> (8 * k) & 255)) } }
        c.send(content: Data(header) + out.prefix(written), completion: .idempotent)
    }

    static func dispatch(_ event: String, _ d: Any) { for s in sockets.values { s.send(op: 0, d, event: event) } }

    private var room: String?

    func received(_ j: Object) {
        let d = j["d"] as? Object ?? [:]
        switch j["op"] as? Int {
        case 1: send(op: 11, NSNull())
        case 2:
            // MOCK_RENEW: hand out a new login, end the session, and from then on only accept the new one.
            if ProcessInfo.processInfo.environment["MOCK_RENEW"] != nil {
                print("identify with \(d["token"] as? String ?? "nothing")")
                if Connection.renewed, d["token"] as? String != "renewed" { close(4004); return }
                var r = ready()
                r["auth_token"] = "renewed"
                send(op: 0, r, event: "READY")
                if !Connection.renewed { Connection.renewed = true; DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.close(4003) } }
                return
            }
            send(op: 0, ready(), event: "READY")
            send(op: 0, supplemental(), event: "READY_SUPPLEMENTAL")
        case 4:
            var v = voiceState(0, d["channel_id"] as? String ?? "")
            v["channel_id"] = d["channel_id"] ?? NSNull()
            v["guild_id"] = d["guild_id"] ?? NSNull()
            v["self_mute"] = d["self_mute"] ?? false
            v["self_deaf"] = d["self_deaf"] ?? false
            v["self_video"] = d["self_video"] ?? false
            v["session_id"] = "mock"
            // You start in the audience of a stage.
            if let to = d["channel_id"] as? String, channelInfo[to]?["type"] as? Int == 13 { for (k, x) in stageState["0"] ?? ["suppress": true] { v[k] = x } } else { stageState = [:] }
            send(op: 0, v, event: "VOICE_STATE_UPDATE")
            let to = d["channel_id"] as? String
            if let to, to != room { send(op: 0, ["token": "t", "guild_id": d["guild_id"] ?? NSNull(), "channel_id": to, "endpoint": "localhost:8790"] as Object, event: "VOICE_SERVER_UPDATE") }
            room = to
        // Watching a stream. The app's test console runs the voice server and the people on it.
        case 20:
            let key = d["stream_key"] as? String ?? ""
            send(op: 0, ["stream_key": key, "rtc_server_id": "5000", "rtc_channel_id": "4999", "region": "here", "viewer_ids": [myID], "paused": false] as Object, event: "STREAM_CREATE")
            send(op: 0, ["stream_key": key, "token": "t", "guild_id": NSNull(), "endpoint": "localhost:8790"] as Object, event: "STREAM_SERVER_UPDATE")
        case 19: send(op: 0, ["stream_key": d["stream_key"] as? String ?? "", "reason": "user_requested"], event: "STREAM_DELETE")
        case 8:
            let gid = (d["guild_id"] as? [String])?.first ?? ""
            let ids = Set(d["user_ids"] as? [String] ?? [])
            let q = (d["query"] as? String)?.lowercased()
            let found = users.indices.filter { (i: Int) -> Bool in
                if ids.contains(uid(i)) { return true }
                guard let q else { return false }
                return (users[i]["global_name"] as! String).lowercased().hasPrefix(q)
            }.prefix(100)
            send(op: 0, ["guild_id": gid, "members": found.map { member($0, gid) }, "chunk_index": 0, "chunk_count": 1] as Object, event: "GUILD_MEMBERS_CHUNK")
        case 37:
            for (gid, s) in d["subscriptions"] as? [String: Object] ?? [:] {
            // Like Discord: who already has a part of a list only hears about changes. All channels here share one list.
            guard let ranges = (s["channels"] as? [String: [[Int]]])?.values.first else { listed[gid] = nil; continue }
            let new = ranges.filter { r in !(listed[gid] ?? []).contains(r) }
            listed[gid] = ranges
            var items: [Object] = []
            let crew: [Int] = users.indices.filter { (i: Int) -> Bool in i % 5 == 0 && i < 100 }
            let online: [Int] = users.indices.filter { (i: Int) -> Bool in i % 5 != 0 && i < 330 }
            let role = String(UInt64(gid)! + 1)
            items.append(["group": ["id": role, "count": crew.count]]); items += crew.map { ["member": member($0, gid)] }
            items.append(["group": ["id": "online", "count": online.count]]); items += online.map { ["member": member($0, gid)] }
            let ops: [Object] = new.compactMap { r in r[0] < items.count ? ["op": "SYNC", "range": r, "items": Array(items[r[0]..<min(r[1] + 1, items.count)])] : nil }
            send(op: 0, ["guild_id": gid, "id": "everyone", "member_count": 4821, "online_count": crew.count + online.count, "groups": [["id": role, "count": crew.count], ["id": "online", "count": online.count]], "ops": ops] as Object, event: "GUILD_MEMBER_LIST_UPDATE")
            }
        default: break
        }
    }

    func route(_ method: String, _ path: String, _ q: [String: String], _ body: Object) -> (Int, Data, String) {
        func json(_ o: Any, _ s: Int = 200) -> (Int, Data, String) { (s, try! JSONSerialization.data(withJSONObject: o), "application/json") }
        let empty = (204, Data(), "application/json")
        if path.hasPrefix("/cdn/soundboard-sounds/") { return (200, tone, "audio/wav") }
        if path.hasPrefix("/cdn/") {
            if path.hasSuffix(".pdf") { return (200, Data(count: 1000), "application/pdf") }
            let size = Int(q["size"] ?? "") ?? 128
            let w = Int(q["width"] ?? q["w"] ?? "") ?? size, h = Int(q["height"] ?? q["h"] ?? "") ?? size
            return (200, picture(path, min(w, 2400), min(h, 2400)), "image/png")
        }
        let p = path.replacingOccurrences(of: "/api/v9/", with: "").split(separator: "/").map(String.init)
        if path.hasPrefix("/upload/") { return (200, Data(), "text/plain") }
        if p.count == 3, p[0] == "channels", p[2] == "attachments", let files = body["files"] as? [Object] {
            return json(["attachments": files.map { ["id": $0["id"]!, "upload_url": "http://localhost:\(port)/upload/\($0["id"]!)", "upload_filename": "up/\($0["filename"]!)"] as Object }])
        }
        if p.count == 6, p[0] == "channels", p[2] == "polls" {
            for a in body["answer_ids"] as? [String] ?? [] { Connection.dispatch("MESSAGE_POLL_VOTE_ADD", ["user_id": myID, "channel_id": p[1], "message_id": p[3], "answer_id": Int(a)!]) }
            return empty
        }
        if p.count == 1, p[0] == "interactions" {
            let channel = body["channel_id"] as! String
            _ = messages(channel)
            sent += 1
            var m = message(channel, sent, 0, author: 4)
            m["content"] = "You ran `\((body["data"] as? Object)?["name"] ?? (body["data"] as? Object)?["custom_id"] ?? "something")`."
            m["reactions"] = nil; m["poll"] = nil; m["attachments"] = [Any](); m["embeds"] = [Any]()
            history[channel]!.insert(m, at: 0)
            Connection.dispatch("MESSAGE_CREATE", m)
            return empty
        }
        if p.count >= 3, p[0] == "channels", p[2] == "messages" {
            let channel = p[1]
            var list = messages(channel)
            if p.count == 4, p[3] == "pins" { return json(["items": list.prefix(60).filter { !($0["attachments"] as! [Any]).isEmpty }.map { ["pinned_at": iso(Date()), "message": $0] as Object }, "has_more": false] as Object) }
            if p.count > 4, p[4] == "ack" { return json(["token": NSNull()]) }
            if p.count == 3, method == "GET" {
                let limit = Int(q["limit"] ?? "") ?? 50
                if let b = q["before"].flatMap(UInt64.init) { list = list.filter { UInt64($0["id"] as! String)! < b } }
                if let a = q["after"].flatMap(UInt64.init) { list = Array(list.filter { UInt64($0["id"] as! String)! > a }.suffix(limit)) }
                if let a = q["around"].flatMap(UInt64.init), let i = list.firstIndex(where: { UInt64($0["id"] as! String)! <= a }) { list = Array(list[max(0, i - limit / 2)...]) }
                return json(Array(list.prefix(limit)))
            }
            if p.count == 3, method == "POST" {
                sent += 1
                var m = message(channel, sent, 0, author: 0)
                m["embeds"] = [Any]()
                m["attachments"] = (body["attachments"] as? [Object] ?? []).enumerated().map { i, a in
                    let n = a["filename"] as! String, image = n.hasSuffix(".png") || n.hasSuffix(".jpg")
                    var o: Object = ["id": String(sent * 100 + i), "filename": n, "size": 48213, "url": "http://localhost:\(port)/cdn/\(n)?w=640&h=400", "proxy_url": "http://localhost:\(port)/cdn/\(n)?w=640&h=400"]
                    if image { o["width"] = 640; o["height"] = 400; o["content_type"] = "image/png" }
                    return o
                }
                m["content"] = body["content"] ?? ""
                m["nonce"] = body["nonce"] ?? NSNull()
                m["reactions"] = nil
                m["poll"] = nil
                if var poll = body["poll"] as? Object {
                    poll["answers"] = (poll["answers"] as! [Object]).enumerated().map { i, a in var a = a; a["answer_id"] = i + 1; return a }
                    poll["expiry"] = iso(Date(timeIntervalSinceNow: 86400))
                    poll["results"] = ["is_finalized": false, "answer_counts": [Any]()] as Object
                    m["poll"] = poll
                }
                if let r = body["message_reference"] as? Object, let id = r["message_id"] as? String { m["type"] = 19; m["message_reference"] = r; if var o = list.first(where: { $0["id"] as? String == id }) { o["referenced_message"] = nil; m["referenced_message"] = o } }
                history[channel]!.insert(m, at: 0)
                Connection.dispatch("MESSAGE_CREATE", m)
                return json(m)
            }
            if p.count == 4, let i = list.firstIndex(where: { $0["id"] as? String == p[3] }) {
                if method == "DELETE" { history[channel]!.remove(at: i); Connection.dispatch("MESSAGE_DELETE", ["id": p[3], "channel_id": channel]); return empty }
                if method == "PATCH" { var m = list[i]; m["content"] = body["content"] ?? ""; m["edited_timestamp"] = iso(Date()); history[channel]![i] = m; Connection.dispatch("MESSAGE_UPDATE", m); return json(m) }
            }
            if p.count >= 7, p[4] == "reactions" {
                let e = p[5].removingPercentEncoding ?? p[5]
                let parts = e.split(separator: ":").map(String.init)
                Connection.dispatch(method == "PUT" ? "MESSAGE_REACTION_ADD" : "MESSAGE_REACTION_REMOVE", ["user_id": myID, "channel_id": channel, "message_id": p[3], "emoji": ["id": parts.count > 1 ? parts[1] : NSNull() as Any, "name": parts[0]]] as Object)
                return empty
            }
            return empty
        }
        if p.count >= 3, p[2] == "threads" {
            let titles = ["Dark mode for the map view", "Weekly walk through the harbour", "Shared recipe book?", "Keyboard shortcuts", "Offline playlists", "A better way to vote"]
            return json(["threads": titles.enumerated().map { i, t in ["id": String(UInt64(p[1])! + UInt64(700 + i)), "type": 11, "name": t, "parent_id": p[1], "guild_id": channelGuild[p[1]] ?? "", "owner_id": uid(i + 1), "message_count": 4 + i * 3, "member_count": 3, "last_message_id": String(snowflake(Double(i) * 9000)), "thread_metadata": ["archived": false, "locked": false], "applied_tags": ["\(p[1])\(i % 2 + 1)"]] as Object },
                         "first_messages": titles.enumerated().map { i, t in var m = message(String(UInt64(p[1])! + UInt64(700 + i)), i, Double(i) * 9000 + 60); m["content"] = "I've been thinking about this for a while. Would anyone else use it?"; return m }, "has_more": false, "total_results": 6] as Object)
        }
        if let r = manage(method, p, body) { return r }
        if p.count >= 3, p[0] == "guilds", p[2] == "messages" {
            let term = (q["content"] ?? "").lowercased()
            let channel = channelInfo.keys.sorted().first { channelGuild[$0] == p[1] }!
            let hits = messages(channel).filter { ($0["content"] as! String).lowercased().contains(term) }
            return json(["total_results": hits.count, "messages": hits.prefix(25).map { [$0] }] as Object)
        }
        if p.count >= 3, p[0] == "users", p[2] == "profile", let u = users.first(where: { $0["id"] as? String == p[1] }) {
            return json(["user": u, "user_profile": ["bio": "Coffee, maps and small programs.", "pronouns": "", "accent_color": 0x5AC8FA], "mutual_guilds": guilds.prefix(3).map { ["id": $0["id"]!, "nick": NSNull()] as Object }, "mutual_friends_count": 4, "connected_accounts": [["type": "github", "name": u["username"]!, "verified": true]]] as Object)
        }
        if path.hasSuffix("/gifs/trending") { return json(["categories": [["name": "wave", "src": "http://localhost:\(port)/cdn/g1.mp4"], ["name": "yes", "src": "http://localhost:\(port)/cdn/g2.png"]]] as Object) }
        if path.hasSuffix("/gifs/search") || path.hasSuffix("/gifs/trending-gifs") { return json((0..<12).map { ["id": "\($0)", "url": "http://localhost:\(port)/cdn/g\($0).png", "gif_src": "http://localhost:\(port)/cdn/g\($0).png?w=300&h=200", "preview": "http://localhost:\(port)/cdn/g\($0).mp4", "src": "http://localhost:\(port)/cdn/g\($0).mp4", "width": 300, "height": 200, "title": ""] as Object }) }
        if path.contains("sticker-packs") { return json(["sticker_packs": [Any]()]) }
        if path.contains("application-command-index") { return json(["applications": [["id": "900", "name": "Pipeline", "icon": NSNull()]], "application_commands": [["id": "901", "application_id": "900", "version": "1", "type": 1, "name": "build", "description": "Start a build", "options": [["type": 3, "name": "branch", "description": "Which branch", "required": true]]], ["id": "902", "application_id": "900", "version": "1", "type": 1, "name": "status", "description": "Show what's running"]]] as Object) }
        if path.hasSuffix("/mentions") { return json(messages(channelInfo.keys.sorted()[0]).prefix(5).map { $0 }) }
        return method == "GET" ? json([Any]()) : empty
    }
}

/// Half a second of silence, as a sound for the soundboard.
let tone: Data = {
    var d = Data("RIFF".utf8)
    func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
    func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
    u32(36 + 8000); d.append(Data("WAVEfmt ".utf8)); u32(16); u16(1); u16(1); u32(8000); u32(16000); u16(2); u16(16)
    d.append(Data("data".utf8)); u32(8000); d.append(Data(count: 8000))
    return d
}()

var sounds: [String: [Object]] = [:]
var bans: [Object] = (20..<24).map { (i: Int) -> Object in
    let why: Any = i % 2 == 0 ? "Kept posting adverts" : NSNull()
    return ["user": users[i], "reason": why]
}
var invites: [Object] = (0..<4).map { (i: Int) -> Object in
    let end: Any = i == 0 ? NSNull() : iso(Date(timeIntervalSinceNow: Double(i) * 90000))
    let channel: Object = ["id": "1", "name": "general"]
    return ["code": "mock\(i)x\(i * 7)", "uses": i * 3, "max_uses": i == 1 ? 10 : 0, "inviter": users[i + 1], "channel": channel, "expires_at": end]
}

/// What a server's managers do: settings, roles, emoji, sounds, invites, bans, the log and stages.
func manage(_ method: String, _ p: [String], _ body: Object) -> (Int, Data, String)? {
    func json(_ o: Any, _ s: Int = 200) -> (Int, Data, String) { (s, try! JSONSerialization.data(withJSONObject: o), "application/json") }
    let empty = (204, Data(), "application/json")
    if method != "GET", ["guilds", "stage-instances", "invites"].contains(p[0]) || p.count > 2 && (p[2] == "permissions" || p[2] == "send-soundboard-sound") { print("\(method) \(p.joined(separator: "/")) \(body.mapValues { "\($0)".prefix(60) })"); fflush(stdout) }
    if p == ["soundboard-default-sounds"] { return json([("quack", "🦆"), ("airhorn", "🔊"), ("cricket", "🦗"), ("golf clap", "👏"), ("sad horn", "🎺"), ("ba dum tss", "🥁")].enumerated().map { (i: Int, s: (String, String)) -> Object in ["sound_id": String(i + 1), "name": s.0, "emoji_name": s.1, "volume": 1, "available": true] }) }
    if p.count == 3, p[2] == "send-soundboard-sound" {
        Connection.dispatch("VOICE_CHANNEL_EFFECT_SEND", ["channel_id": p[1], "guild_id": channelGuild[p[1]] ?? "", "user_id": myID, "sound_id": body["sound_id"]!, "sound_volume": 1] as Object)
        return empty
    }
    if p.count == 4, p[0] == "channels", p[2] == "permissions", var c = channelInfo[p[1]] {
        var l = (c["permission_overwrites"] as? [Object] ?? []).filter { $0["id"] as? String != p[3] }
        if method == "PUT" { var o = body; o["id"] = p[3]; l.append(o) }
        c["permission_overwrites"] = l
        c["guild_id"] = channelGuild[p[1]]
        channelInfo[p[1]] = c
        Connection.dispatch("CHANNEL_UPDATE", c)
        return empty
    }
    if p[0] == "stage-instances" {
        let id = body["channel_id"] as? String ?? p.last!
        Connection.dispatch(method == "POST" ? "STAGE_INSTANCE_CREATE" : method == "DELETE" ? "STAGE_INSTANCE_DELETE" : "STAGE_INSTANCE_UPDATE", ["channel_id": id, "guild_id": channelGuild[id] ?? "", "topic": body["topic"] ?? ""] as Object)
        return empty
    }
    if p[0] == "invites", method == "DELETE" { invites.removeAll { $0["code"] as? String == p[1] }; return empty }
    guard p[0] == "guilds", p.count >= 2, let g = guilds.firstIndex(where: { $0["id"] as? String == p[1] }) else { return nil }
    var properties = guilds[g]["properties"] as! Object
    if p.count == 2 {
        if method == "PATCH" { for (k, v) in body where k != "icon" { properties[k] = v }; guilds[g]["properties"] = properties; Connection.dispatch("GUILD_UPDATE", properties) }
        return json(properties)
    }
    switch p[2] {
    case "roles":
        var roles = guilds[g]["roles"] as! [Object]
        if method == "POST" {
            for i in roles.indices where i > 0 { roles[i]["position"] = (roles[i]["position"] as! Int) + 1 }
            sent += 1
            roles.append(["id": String(UInt64(p[1])! + 900 + UInt64(sent)), "name": body["name"]!, "color": 0, "position": 1, "permissions": "0", "hoist": false, "mentionable": false, "managed": false])
            guilds[g]["roles"] = roles
            Connection.dispatch("GUILD_ROLE_CREATE", ["guild_id": p[1], "role": roles.last!] as Object)
            return json(roles.last!)
        }
        if p.count == 4, let i = roles.firstIndex(where: { $0["id"] as? String == p[3] }) {
            if method == "DELETE" { roles.remove(at: i); Connection.dispatch("GUILD_ROLE_DELETE", ["guild_id": p[1], "role_id": p[3]]) } else { for (k, v) in body { roles[i][k] = v }; Connection.dispatch("GUILD_ROLE_UPDATE", ["guild_id": p[1], "role": roles[i]] as Object) }
            guilds[g]["roles"] = roles
            return empty
        }
        return json(roles)
    case "soundboard-sounds":
        var l = sounds[p[1]] ?? (0..<8).map { (i: Int) -> Object in
            let names = ["hello there", "oh no", "drumroll", "wow", "bruh", "tada", "nope", "goal"]
            let emoji: Any = i % 2 == 0 ? "🎉" : NSNull()
            return ["sound_id": String(UInt64(p[1])! + UInt64(i)), "name": names[i], "emoji_name": emoji, "volume": 0.8, "available": true]
        }
        if method == "POST" { sent += 1; l.append(["sound_id": String(UInt64(p[1])! + 100 + UInt64(sent)), "name": body["name"]!, "volume": 1, "available": true]) }
        if p.count == 4 { if method == "DELETE" { l.removeAll { $0["sound_id"] as? String == p[3] } } else if let i = l.firstIndex(where: { $0["sound_id"] as? String == p[3] }) { l[i]["name"] = body["name"] } }
        sounds[p[1]] = l
        return json(["items": l])
    case "emojis":
        var l = guilds[g]["emojis"] as! [Object]
        if method == "POST" { sent += 1; l.append(["id": String(UInt64(p[1])! + 60_000 + UInt64(sent)), "name": body["name"]!, "animated": false, "available": true]) }
        if p.count == 4 { if method == "DELETE" { l.removeAll { $0["id"] as? String == p[3] } } else if let i = l.firstIndex(where: { $0["id"] as? String == p[3] }) { l[i]["name"] = body["name"] } }
        guilds[g]["emojis"] = l
        Connection.dispatch("GUILD_EMOJIS_UPDATE", ["guild_id": p[1], "emojis": l] as Object)
        return json(l)
    case "invites": return json(invites)
    case "bans":
        if method == "DELETE" { bans.removeAll { ($0["user"] as! Object)["id"] as? String == p[3] } } else if method == "PUT" { bans.append(["user": users.first { $0["id"] as? String == p[3] }!, "reason": NSNull()]) }
        return json(bans)
    case "audit-logs":
        let kinds = [31, 11, 25, 22, 72, 40, 60, 1, 27, 130]
        return json(["users": Array(users.prefix(40)), "audit_log_entries": (0..<60).map { (i: Int) -> Object in
            let k = kinds[i % 10]
            let base = UInt64(p[1])!
            let target: String = k == 31 ? String(base + 2) : k == 11 ? String(base + 1001) : uid(i % 30 + 6)
            let changes: [Object] = k == 60 || k == 130 ? [["key": "name", "new_value": "party"]] : []
            let why: Any = k == 22 ? "Adverts" : NSNull()
            return ["id": String(snowflake(Double(i) * 5000, i)), "user_id": uid(i % 6), "target_id": target, "action_type": k, "changes": changes, "reason": why]
        }])
    case "voice-states":
        let i = p[3] == "@me" ? 0 : users.firstIndex { $0["id"] as? String == p[3] } ?? 0
        var v = voiceState(i, body["channel_id"] as! String)
        v["guild_id"] = p[1]
        v["session_id"] = i == 0 ? "mock" : "x"
        var s = stageState["\(i)"] ?? ["suppress": true, "request_to_speak_timestamp": NSNull()]
        for k in ["suppress", "request_to_speak_timestamp"] { if let x = body[k] { s[k] = x } }
        stageState["\(i)"] = s
        for (k, x) in s { v[k] = x }
        Connection.dispatch("VOICE_STATE_UPDATE", v)
        return empty
    default: return nil
    }
}
var stageState: [String: Object] = [:]

let listener = try NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: port)!)
listener.newConnectionHandler = { Connection($0).start() }
listener.start(queue: .main)
print("mockcord on localhost:\(port): \(serverCount) servers, \(channelInfo.count) channels")

// A busy account: messages and typing keep arriving.
if ProcessInfo.processInfo.environment["MOCK_QUIET"] == nil {
    let everywhere = channelInfo.keys.sorted().filter { ($0.hasPrefix("4") || (channelInfo[$0]!["type"] as! Int) == 0) }
    var n = 1000
    let t = DispatchSource.makeTimerSource(queue: .main)
    t.schedule(deadline: .now() + 3, repeating: 1.5)
    t.setEventHandler {
        guard !Connection.sockets.isEmpty else { return }
        n += 1
        let channel = n % 6 == 0 ? everywhere[0] : pick(everywhere)
        var m = message(channel, n, 0)
        m["guild_id"] = channelGuild[channel]
        _ = messages(channel)
        history[channel]!.insert(m, at: 0)
        Connection.dispatch("MESSAGE_CREATE", m)
        var typing: Object = ["channel_id": everywhere[0], "user_id": uid(n % 30 + 1), "timestamp": Int(Date().timeIntervalSince1970)]
        typing["guild_id"] = channelGuild[everywhere[0]]
        if n % 5 == 0 { Connection.dispatch("TYPING_START", typing) }
    }
    t.resume()
    withExtendedLifetime(t) { dispatchMain() }
}
dispatchMain()
