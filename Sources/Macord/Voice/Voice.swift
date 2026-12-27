import AVFoundation
import AppKit

/// The voice channel or call you're in: one connection for the call, and one for each shared screen.
final class Voice {
    static let shared = Voice()

    private(set) var channel: Channel?
    private(set) var muted = UserDefaults.standard.bool(forKey: "muted")
    private(set) var deafened = UserDefaults.standard.bool(forKey: "deafened")
    private(set) var isConnected = false
    /// End-to-end encrypted, and the code to compare with the others.
    private(set) var isPrivate = false
    private(set) var code: String?
    private(set) var stateText = ""
    private(set) var since: Date?

    var inputDevice: String? { get { UserDefaults.standard.string(forKey: "inputDevice") } set { UserDefaults.standard.set(newValue, forKey: "inputDevice"); startAudio() } }
    var outputDevice: String? { get { UserDefaults.standard.string(forKey: "outputDevice") } set { UserDefaults.standard.set(newValue, forKey: "outputDevice"); startAudio() } }
    var sensitivity: Float { get { UserDefaults.standard.object(forKey: "sensitivity") as? Float ?? -50 } set { UserDefaults.standard.set(newValue, forKey: "sensitivity"); audio?.sensitivity = newValue } }
    var processing: Bool { get { UserDefaults.standard.object(forKey: "processing") as? Bool ?? true } set { UserDefaults.standard.set(newValue, forKey: "processing"); startAudio() } }

    // MARK: Telling the rest of the app

    private struct Observer { weak var owner: AnyObject?; let handler: () -> Void }
    private var observers: [Observer] = [], listeners: [Observer] = []
    func observe(_ o: AnyObject, _ f: @escaping () -> Void) { observers.append(.init(owner: o, handler: f)) }
    /// Just for who's talking, which changes all the time.
    func observeSpeaking(_ o: AnyObject, _ f: @escaping () -> Void) { listeners.append(.init(owner: o, handler: f)) }
    private func emit() { observers.removeAll { $0.owner == nil }; observers.forEach { $0.handler() } }

    // MARK: Joining and leaving

    private var rtc: RTC?
    private(set) var audio: Audio?
    private var session = "", token = "", endpoint = ""
    private var ring = false
    private var deadline: DispatchWorkItem?
    private var meter: Timer?
    private var talking: Set<Snowflake> = []
    private var watching = false

    /// Hooks into the gateway. Called once, at launch.
    func start() {
        guard !watching else { return }
        watching = true
        Store.shared.onVoiceEvent = { [weak self] name, d in self?.event(name, d) }
        Store.shared.observe(self) { [weak self] c in
            guard let self, let channel = self.channel else { return }
            switch c {
            // A new session means Discord has forgotten that we were in a call.
            case .ready: self.disconnect(); self.stateText = "Reconnecting…"; self.announce(); self.expectServer(); self.emit()
            case .guild where channel.guildID != 0 && Store.shared.channels[channel.id] == nil: self.leave()
            default: break
            }
        }
    }

    /// Waits for the first call, because it loads all of CoreAudio.
    private lazy var followDevices: Void = {
        for s in [kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDevices] {
            var a = AudioObjectPropertyAddress(mSelector: s, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, .main) { [weak self] _, _ in self?.devicesChanged() }
        }
    }()

    func join(_ c: Channel, ring: Bool = false) {
        guard channel?.id != c.id else { return }
        guard c.guildID == 0 || Store.shared.can(Permission.connect, in: c) else { Alert.show("You can't join \(c.name)", "You don't have permission to connect to this channel."); return }
        stopSharing(); stopCamera()
        lives.values.forEach { $0.rtc?.stop() }
        lives = [:]
        disconnect()
        channel = c
        self.ring = ring
        stateText = "Connecting…"
        session = ""; token = ""; endpoint = ""
        announce()
        expectServer()
        emit()
        if Endpoint.mock == nil, AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { _ in DispatchQueue.main.async { self.startAudio() } }
        }
    }

    func leave() {
        guard channel != nil else { return }
        end()
        Store.shared.gateway.send(4, ["guild_id": NSNull(), "channel_id": NSNull(), "self_mute": muted, "self_deaf": deafened, "self_video": false] as [String: Any])
        Sound.leave.play()
    }

    private func end(_ why: String? = nil) {
        stopSharing(); stopCamera()
        lives.values.forEach { $0.rtc?.stop() }
        lives = [:]
        disconnect()
        channel = nil
        stateText = ""
        emit()
        if let why { Alert.show("The call ended", why) }
    }

    /// Drops the media connection, but remembers which channel we're in.
    private func disconnect() {
        deadline?.cancel()
        rtc?.stop(); rtc = nil
        audio?.stop(); audio = nil
        meter?.invalidate(); meter = nil
        talking = []
        cameras = [:]
        pictures = pictures.filter { $0.key.kind == .stream }
        isConnected = false; isPrivate = false; code = nil; since = nil
        before = .speaker; accepted = false
    }

    /// Tells everybody where we are, and whether we can be heard and seen.
    private func announce() {
        guard let c = channel else { return }
        Store.shared.gateway.send(4, ["guild_id": c.guildID == 0 ? NSNull() : String(c.guildID) as Any, "channel_id": String(c.id), "self_mute": muted || deafened, "self_deaf": deafened, "self_video": camera != nil] as [String: Any])
    }

    private func expectServer() {
        deadline?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self, self.channel != nil, self.rtc == nil else { return }
            self.leave()
            Alert.show("Couldn't join", "Discord didn't give us a voice server. The channel may be full.")
        }
        deadline = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: w)
    }

    private func event(_ name: String, _ d: JSON) {
        switch name {
        case "VOICE_STATE_UPDATE":
            guard let c = channel else { return }
            let id = d["channel_id"].id
            guard d["session_id"].text == Store.shared.sessionID else {
                // Joined with another device, which throws this one out.
                if id != 0 { end() }
                return
            }
            if id == 0 { end(); return }
            session = d["session_id"].text
            stageChanged()
            if id != c.id, let n = Store.shared.channels[id] { channel = n; disconnect(); token = ""; expectServer(); stateText = "Moving…"; emit() }
            connect()
        case "VOICE_SERVER_UPDATE":
            guard let c = channel, d["guild_id"].id == c.guildID, c.guildID != 0 || d["channel_id"].id == c.id else { return }
            disconnect()
            token = d["token"].text
            endpoint = d["endpoint"].text
            stateText = "Connecting…"
            if endpoint.isEmpty { emit(); expectServer() } else { connect() }
        default: live(name, d)
        }
    }

    private func connect() {
        guard let c = channel, rtc == nil, !session.isEmpty, !token.isEmpty, !endpoint.isEmpty, let me = Store.shared.me else { return }
        deadline?.cancel()
        let r = RTC(.init(server: c.guildID == 0 ? c.id : c.guildID, channel: c.id, group: c.id, user: me.id, session: session, token: token, endpoint: endpoint))
        rtc = r
        r.onState = { [weak self, weak r] s in
            guard let self, let r, r === self.rtc else { return }
            switch s {
            case .connecting: self.stateText = "Connecting…"
            case .reconnecting: self.stateText = "Reconnecting…"; self.isConnected = false
            case .connected: self.connected()
            case .ended(let why): self.end(why); Store.shared.gateway.send(4, ["guild_id": NSNull(), "channel_id": NSNull(), "self_mute": self.muted, "self_deaf": self.deafened] as [String: Any]); return
            }
            self.emit()
        }
        r.onPrivacy = { [weak self] on, code in self?.isPrivate = on; self?.code = code; self?.emit() }
        r.onVideoSource = { [weak self] u, on in
            guard let self else { return }
            if on { self.cameras[u] = true } else { self.cameras[u] = nil; self.pictures[.init(user: u, kind: .camera)] = nil }
            self.emit()
        }
        r.onFrame = { [weak self] u, f in self?.router.show(f, .init(user: u, kind: .camera)) }
        r.onKeyframeWanted = { [weak self] in self?.camera?.encoder.keyframe() }
        startAudio()
        r.start()
    }

    private func connected() {
        let first = since == nil
        isConnected = true
        stateText = "Connected"
        if since == nil { since = Date() }
        if camera != nil { showCamera() }
        guard first else { return }
        Sound.join.play()
        if ring, let c = channel, c.guildID == 0 {
            ring = false
            API.shared.post("/channels/\(c.id)/call/ring", ["recipients": NSNull()] as [String: Any])
        }
    }

    // MARK: Sound

    private func startAudio() {
        guard let rtc else { return }
        _ = followDevices
        let a = audio ?? Audio()
        audio = a
        a.isMuted = isQuiet
        a.isDeafened = deafened
        a.sensitivity = sensitivity
        for (k, v) in volumes { if let id = UInt64(k) { a.setVolume(v, for: id); a.setVolume(v, for: id | Voice.streamBit) } }
        a.onPacket = { [weak rtc] p in rtc?.send(audio: p) }
        rtc.onAudio = { [weak a] user, packet, seq, _ in a?.receive(user, packet, seq) }
        if Endpoint.mock == nil {
            let allowed = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
            if !a.start(input: allowed, inputDevice: AudioDevices.find(inputDevice, input: true), outputDevice: AudioDevices.find(outputDevice, input: false), processing: processing, bitrate: Int(channel?.bitrate ?? 64000)) { stateText = "No sound" }
        } else {
            #if DEBUG
            a.startTest()
            #endif
        }
        if meter == nil {
            meter = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in self?.listen() }
            meter?.tolerance = 0.03
        }
    }

    private func devicesChanged() {
        guard audio != nil else { return }
        Delay.shared.after(0.5) { [weak self] in self?.startAudio() }
    }

    private func listen() {
        guard let audio else { return }
        var now = Set(audio.talking.map { $0 & ~Voice.streamBit })
        if let me = Store.shared.me, !isQuiet, audio.hasInput || Endpoint.mock != nil, audio.level > sensitivity { now.insert(me.id) }
        guard now != talking else { return }
        talking = now
        listeners.removeAll { $0.owner == nil }
        listeners.forEach { $0.handler() }
    }

    func isSpeaking(_ id: Snowflake) -> Bool { talking.contains(id) }

    private var volumes: [String: Float] { get { UserDefaults.standard.dictionary(forKey: "volumes") as? [String: Float] ?? [:] } set { UserDefaults.standard.set(newValue, forKey: "volumes") } }
    func volume(of id: Snowflake) -> Float { volumes[String(id)] ?? 1 }
    func setVolume(_ v: Float, for id: Snowflake) {
        volumes[String(id)] = v == 1 ? nil : v
        audio?.setVolume(v, for: id)
        audio?.setVolume(v, for: id | Voice.streamBit)
    }

    func toggleMute() {
        if deafened { deafened = false; muted = false } else { muted.toggle() }
        switched(on: !muted)
    }
    func toggleDeafen() { deafened.toggle(); switched(on: !deafened) }
    private func switched(on: Bool) {
        UserDefaults.standard.set(muted, forKey: "muted")
        UserDefaults.standard.set(deafened, forKey: "deafened")
        audio?.isMuted = isQuiet
        audio?.isDeafened = deafened
        if channel != nil { (on ? Sound.on : Sound.off).play() }
        announce()
        emit()
    }

    // MARK: Stages

    enum Place { case speaker, audience, asking, invited }
    /// Where I am on a stage. Elsewhere everybody is a speaker.
    var place: Place {
        guard let c = channel, c.type == .stage, let v = Store.shared.guilds[c.guildID]?.voice[Store.shared.me.id] else { return .speaker }
        return v.suppress ? (v.raised ? .asking : .audience) : v.raised ? .invited : .speaker
    }
    private var isQuiet: Bool { muted || deafened || place != .speaker }
    private var before = Place.speaker, accepted = false

    private func stageChanged() {
        let now = place, was = before
        before = now
        guard now != was else { return }
        // Somebody else put me on stage: my microphone doesn't open until I say so.
        if now == .speaker, channel?.type == .stage, was != .speaker, !accepted, !muted { muted = true; UserDefaults.standard.set(true, forKey: "muted"); announce() }
        accepted = false
        audio?.isMuted = isQuiet
        emit()
        if now == .invited {
            Alert.confirm("You're invited to speak", "Everyone on this stage will be able to hear you.", "Speak", destructive: false) { [weak self] in self?.speak(true) }
        }
    }

    func speak(_ on: Bool) { accepted = on; stage(["suppress": !on, "request_to_speak_timestamp": NSNull()]) }
    func raiseHand(_ on: Bool) { stage(["request_to_speak_timestamp": on ? ISO8601DateFormatter().string(from: Date()) as Any : NSNull()]) }
    private func stage(_ body: [String: Any]) {
        guard let c = channel, c.type == .stage else { return }
        var b = body
        b["channel_id"] = String(c.id)
        API.shared.patch("/guilds/\(c.guildID)/voice-states/@me", b) { if !$0.ok { Alert.show("That didn't work", $0.problem) } }
    }

    // MARK: Pictures

    struct Picture: Hashable { enum Kind { case camera, stream }; var user: Snowflake; var kind: Kind }
    private(set) var cameras: [Snowflake: Bool] = [:]
    private var pictures: [Picture: Screen] = [:] { didSet { router.screens = pictures } }
    private let router = Router()

    /// Hands frames to the right screen without going through the main thread.
    private final class Router {
        private let lock = NSLock()
        private var all: [Picture: Screen] = [:]
        var screens: [Picture: Screen] { get { lock.withLock { all } } set { lock.withLock { all = newValue } } }
        func show(_ f: Data, _ p: Picture) { screens[p]?.show(f) }
    }

    /// Somebody's camera or screen. Asking for it starts the download, `hide` ends it.
    func picture(_ p: Picture) -> Screen? {
        if let s = pictures[p] { return s }
        let connection: RTC?
        switch p.kind {
        case .camera: connection = cameras[p.user] != nil ? rtc : nil
        case .stream: connection = lives.values.first { $0.owner == p.user && $0.owner != Store.shared.me?.id }?.rtc
        }
        guard let connection else { return nil }
        let s = Screen()
        s.onTrouble = { [weak connection] in connection?.refresh(p.user) }
        pictures[p] = s
        connection.watch(p.user, quality: 100)
        return s
    }

    func hide(_ p: Picture) {
        guard pictures.removeValue(forKey: p) != nil, p.kind == .camera else { return }
        rtc?.watch(p.user, quality: 0)
    }

    private(set) var camera: Camera?

    func toggleCamera() {
        if camera != nil { stopCamera(); announce(); emit(); return }
        guard channel != nil else { return }
        AVCaptureDevice.requestAccess(for: .video) { ok in
            DispatchQueue.main.async {
                guard ok else { Alert.show("Macord can't use the camera", "Allow it in System Settings › Privacy & Security › Camera."); return }
                guard self.channel != nil, self.camera == nil else { return }
                guard let d = AVCaptureDevice.default(for: .video), let c = Camera(d) else { Alert.show("Couldn't start the camera", "No camera was found, or another app is using it."); return }
                self.camera = c
                self.showCamera()
                self.announce()
                self.emit()
            }
        }
    }
    private func showCamera() {
        guard let camera, let rtc else { return }
        camera.encoder.onFrame = { [weak rtc] f, t in rtc?.send(video: f, time: t) }
        rtc.setVideo(true, width: 1280, height: 720, bitrate: 2_000_000)
        camera.encoder.keyframe()
    }
    private func stopCamera() {
        guard let c = camera else { return }
        c.encoder.onFrame = nil
        c.stop()
        camera = nil
        rtc?.setVideo(false)
    }

    // MARK: Shared screens

    static let streamBit: UInt64 = 1 << 63

    private final class Live {
        let key: String, owner: Snowflake
        var server: Snowflake = 0, channel: Snowflake = 0, token = "", endpoint = ""
        var viewers = 0
        var rtc: RTC?
        init(_ k: String) { key = k; owner = k.split(separator: ":").last.flatMap { UInt64($0) } ?? 0 }
    }
    private var lives: [String: Live] = [:]
    private(set) var share: ScreenShare?
    private var shareSize = (1280, 720)
    var isSharing: Bool { share != nil }
    var viewers: Int { lives.values.first { $0.owner == Store.shared.me?.id }?.viewers ?? 0 }

    private func key(_ user: Snowflake) -> String? { channel.map { $0.guildID == 0 ? "call:\($0.id):\(user)" : "guild:\($0.guildID):\($0.id):\(user)" } }

    func isWatching(_ user: Snowflake) -> Bool { key(user).map { lives[$0] != nil } ?? false }

    func watch(_ user: Snowflake) {
        guard let k = key(user), lives[k] == nil else { return }
        lives[k] = Live(k)
        Store.shared.gateway.send(20, ["stream_key": k])
        emit()
    }

    func unwatch(_ user: Snowflake) {
        guard let k = key(user), lives[k] != nil else { return }
        Store.shared.gateway.send(19, ["stream_key": k])
        drop(k)
    }

    private func drop(_ k: String) {
        guard let l = lives.removeValue(forKey: k) else { return }
        l.rtc?.stop()
        audio?.remove(l.owner | Voice.streamBit)
        pictures[.init(user: l.owner, kind: .stream)] = nil
        if l.owner == Store.shared.me?.id { share?.onEnd = nil; share?.stop(); share = nil }
        emit()
    }

    func toggleShare() {
        if share != nil { stopSharing(); emit(); return }
        guard let c = channel, let me = Store.shared.me, let k = key(me.id) else { return }
        guard c.guildID == 0 || Store.shared.can(Permission.stream, in: c) else { Alert.show("You can't share here", "You don't have permission to share your screen in this channel."); return }
        let s = ScreenShare()
        share = s
        s.onEnd = { [weak self] in self?.stopSharing(); self?.emit() }
        s.onStart = { [weak self] w, h in
            guard let self, self.channel?.id == c.id else { return }
            self.shareSize = (w, h)
            self.lives[k] = Live(k)
            Store.shared.gateway.send(18, ["type": c.guildID == 0 ? "call" : "guild", "guild_id": c.guildID == 0 ? NSNull() : String(c.guildID) as Any, "channel_id": String(c.id), "preferred_region": NSNull()] as [String: Any])
            self.emit()
        }
        s.pick()
        emit()
    }

    private func stopSharing() {
        guard let s = share else { return }
        s.onEnd = nil
        s.stop()
        share = nil
        if let me = Store.shared.me, let k = key(me.id), let l = lives.removeValue(forKey: k) {
            l.rtc?.stop()
            Store.shared.gateway.send(19, ["stream_key": k])
        }
    }

    private func live(_ name: String, _ d: JSON) {
        let k = d["stream_key"].text
        guard let l = lives[k] else { return }
        switch name {
        case "STREAM_CREATE", "STREAM_UPDATE":
            if d["rtc_server_id"].id != 0 { l.server = d["rtc_server_id"].id }
            if d["rtc_channel_id"].id != 0 { l.channel = d["rtc_channel_id"].id }
            l.viewers = d["viewer_ids"].count
            open(l)
            emit()
        case "STREAM_SERVER_UPDATE":
            l.rtc?.stop(); l.rtc = nil
            l.token = d["token"].text
            l.endpoint = d["endpoint"].text
            open(l)
        case "STREAM_DELETE":
            let reason = d["reason"].text
            drop(k)
            if reason == "stream_full" { Alert.show("This stream is full", "Discord limits how many people can watch.") }
        default: break
        }
    }

    private func open(_ l: Live) {
        guard l.rtc == nil, l.server != 0, !l.token.isEmpty, !l.endpoint.isEmpty, let me = Store.shared.me else { return }
        let mine = l.owner == me.id
        let r = RTC(.init(server: l.server, channel: l.channel == 0 ? channel?.id ?? 0 : l.channel, group: l.server - 1, user: me.id, session: session, token: l.token, endpoint: l.endpoint))
        r.speakingFlag = 2
        l.rtc = r
        let owner = l.owner, size = shareSize
        r.onState = { [weak self, weak r] s in
            guard let self, let r, self.lives[l.key]?.rtc === r else { return }
            switch s {
            case .ended: Store.shared.gateway.send(19, ["stream_key": l.key]); self.drop(l.key)
            case .connected:
                if mine {
                    r.setVideo(true, width: size.0, height: size.1, bitrate: 3_500_000)
                    Store.shared.gateway.send(22, ["stream_key": l.key, "paused": false] as [String: Any])
                    self.share?.encoder.keyframe()
                }
                self.emit()
            default: break
            }
        }
        if mine {
            share?.encoder.onFrame = { [weak r] f, t in r?.send(video: f, time: t) }
            share?.onSound = { [weak r] p in r?.send(audio: p) }
            r.onKeyframeWanted = { [weak self] in self?.share?.encoder.keyframe() }
        } else {
            r.onAudio = { [weak self] _, p, seq, _ in self?.audio?.receive(owner | Voice.streamBit, p, seq) }
            r.onFrame = { [weak self] _, f in self?.router.show(f, .init(user: owner, kind: .stream)) }
        }
        r.start()
        emit()
    }
}

/// Runs only the last of several quick requests.
final class Delay: NSObject {
    static let shared = Delay()
    private var work: DispatchWorkItem?
    func after(_ s: Double, _ f: @escaping () -> Void) { work?.cancel(); let w = DispatchWorkItem(block: f); work = w; DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: w) }
}

/// Short sounds that come with macOS.
enum Sound: String {
    case join = "Bottle", leave = "Bubble", on = "Pop", off = "Tink", ring = "Submarine"
    func play() {
        guard Endpoint.mock == nil, let s = NSSound(named: rawValue) else { return }
        s.volume = self == .ring ? 0.8 : 0.35
        s.play()
    }
}
