import CommonCrypto
import CryptoKit
import Foundation

/// Discord's end-to-end encryption for calls (the DAVE protocol, version 1): keys come from an MLS
/// group of everybody in the call, and every audio and video frame is sealed before it leaves the Mac.
final class Dave {
    static let protocolVersion = 1

    enum Outcome { case ready, ignored, broken }

    private let user: Snowflake
    private let group: Data
    private var external: Data?
    private var invitation: MLS.Invitation?
    /// The group everybody agreed on.
    private var current: MLS.Group?
    /// Ours alone, until somebody's commit wins.
    private var pending: MLS.Group?
    private var proposed: (commit: Data, next: MLS.Group)?
    /// One identity for as long as the app runs, so others see the same person in a call and its streams.
    static let identity = P256.Signing.PrivateKey()
    private let signer: P256.Signing.PrivateKey
    /// Who the server says is here. Nobody else gets in.
    var expected: Set<Snowflake>

    init(user: Snowflake, group: Snowflake, signer: P256.Signing.PrivateKey = Dave.identity) {
        self.user = user
        self.signer = signer
        self.group = Data().u64(group)
        expected = [user]
    }

    // MARK: Agreeing on keys

    func reset() { current = nil; pending = nil; proposed = nil; invitation = nil }

    func setExternal(_ d: Data) { external = d; prepare() }

    /// A fresh key package, to be sent as opcode 26.
    func keyPackage() -> Data? {
        invitation = try? MLS.Invitation(identity: Data().u64(user), signer: signer)
        pending = nil
        prepare()
        return invitation?.message
    }

    private func prepare() {
        guard current == nil, let external, let invitation else { return }
        pending = MLS.Group(id: group, external: external, invitation)
    }

    private func isExpected(_ identity: Data) -> Bool { identity.count == 8 && expected.contains(identity.reduce(0) { $0 << 8 | UInt64($1) }) }

    /// Opcode 27. Returns the commit and welcome to answer with.
    func proposals(_ d: Data) -> Data? {
        guard var g = current ?? pending else { return nil }
        do {
            var r = MLS.Reader(d)
            let revoking = try r.u8() == 1
            var list = MLS.Reader(try r.vector())
            while !list.isAtEnd { if revoking { g.revoke(try list.vector()) } else { try g.append(&list, allowed: isExpected) } }
            if current != nil { current = g } else { pending = g }
            guard !g.proposals.isEmpty else { proposed = nil; return nil }
            let c = try g.commit()
            proposed = (c.commit, c.next)
            return c.commit + (c.welcome ?? Data())
        } catch { return nil }
    }

    /// Opcode 29: the commit that won.
    func commit(_ d: Data) -> Outcome {
        if let p = proposed, p.commit == d { return enter(p.next) }
        // Without a group of our own yet, a welcome is on its way instead.
        guard let current else { return .ignored }
        guard let next = try? current.following(d) else { return .broken }
        return enter(next)
    }

    /// Opcode 30.
    func welcome(_ d: Data) -> Outcome {
        guard let external, let invitation else { return .ignored }
        guard let g = try? MLS.Group(welcome: d, invitation, id: group, external: external), g.members.allSatisfy(isExpected) else { return .broken }
        return enter(g)
    }

    private func enter(_ g: MLS.Group) -> Outcome {
        current = g
        pending = nil
        proposed = nil
        epochs.insert(Epoch(g), at: 0)
        return .ready
    }

    /// Something to compare out loud, to be sure nobody is listening in.
    var code: String? {
        guard let a = current?.secrets.authenticator, a.count >= 30 else { return nil }
        return (0..<6).map { i in String(format: "%05llu", a[(i * 5)..<(i * 5 + 5)].reduce(UInt64(0)) { $0 << 8 | UInt64($1) } % 100_000) }.joined(separator: " ")
    }

    // MARK: Frames

    /// The keys of one sender, which move on every 2²⁴ frames.
    private struct Ratchet {
        var secret: Data
        var generation: UInt32 = 0
        var keys: [UInt32: Data] = [:]
        mutating func key(_ g: UInt32) -> Data? {
            if let k = keys[g] { return k }
            guard g >= generation, g - generation < 256 else { return nil }
            while generation <= g {
                let c = Data().u32(generation)
                keys[generation] = MLS.expand(secret, label: "key", c, 16)
                secret = MLS.expand(secret, label: "secret", c)
                if generation >= 2 { keys[generation - 2] = nil }
                generation += 1
            }
            return keys[g]
        }
    }

    private final class Epoch {
        let group: MLS.Group
        var ratchets: [Snowflake: Ratchet] = [:]
        var retired: Date?
        init(_ g: MLS.Group) { group = g }
        func key(_ user: Snowflake, _ generation: UInt32) -> Data? {
            if ratchets[user] == nil {
                let id = withUnsafeBytes(of: user.littleEndian) { Data($0) }
                ratchets[user] = Ratchet(secret: group.export("Discord Secure Frames v0", id, 16))
            }
            return ratchets[user]!.key(generation)
        }
    }

    /// Newest first. Older ones stay for ten seconds, for what's still on its way.
    private var epochs: [Epoch] = []
    private var sending: Epoch?
    private var counter: UInt32 = 0
    /// Whether frames that aren't encrypted are let through, as in a call with people on old apps.
    private(set) var passthrough = true
    var isEncrypted: Bool { sending != nil }

    /// The server says everyone's ready: start using the newest keys, or none.
    func execute(version: Int) {
        if version == 0 { sending = nil; passthrough = true } else if let e = epochs.first {
            if sending !== e { sending = e; counter = 0 }
            passthrough = false
        }
        for e in epochs where e !== sending && e.retired == nil { e.retired = Date() }
    }

    static let silence = Data([0xF8, 0xFF, 0xFE])

    private static func leb(_ v: Int) -> Data {
        var v = v, d = Data()
        while v >= 0x80 { d.append(UInt8(v & 0x7F) | 0x80); v >>= 7 }
        d.append(UInt8(v))
        return d
    }

    /// `clear` lists the parts that must stay readable for the server to pass video along.
    func encrypt(_ frame: Data, clear: [Range<Int>] = [], avoidStartCodes: Bool = false) -> Data? {
        guard let sending else { return passthrough ? frame : nil }
        let frame = Data(frame)
        for _ in 0..<10 {
            counter &+= 1
            guard let key = sending.key(user, counter >> 24) else { return nil }
            var aad = Data(), text = Data(), at = 0
            for r in clear { text += frame[at..<r.lowerBound]; aad += frame[r]; at = r.upperBound }
            text += frame[at...]
            let nonce = Data(count: 8) + withUnsafeBytes(of: counter.littleEndian) { Data($0) }
            guard let n = try? AES.GCM.Nonce(data: nonce), let box = try? AES.GCM.seal(text, using: SymmetricKey(data: key), nonce: n, authenticating: aad) else { return nil }
            let cipher = Data(box.ciphertext)
            var out = Data(capacity: frame.count + 24)
            var from = 0
            at = 0
            for r in clear { let k = r.lowerBound - at; out += cipher[from..<from + k]; from += k; out += frame[r]; at = r.upperBound }
            out += cipher[from...]
            var tail = Data(box.tag.prefix(8)) + Dave.leb(Int(counter))
            for r in clear { tail += Dave.leb(r.lowerBound) + Dave.leb(r.count) }
            tail.append(UInt8(tail.count + 3))
            out += tail + [0xFA, 0xFA]
            if avoidStartCodes, Dave.hasStartCode(out, outside: clear) { continue }
            return out
        }
        return nil
    }

    private static func hasStartCode(_ d: Data, outside clear: [Range<Int>]) -> Bool {
        var i = 0
        while i + 2 < d.count {
            if d[i] == 0, d[i + 1] == 0, d[i + 2] <= 1, !clear.contains(where: { $0.contains(i) && $0.contains(i + 2) }) { return true }
            i += 1
        }
        return false
    }

    func decrypt(_ frame: Data, from sender: Snowflake) -> Data? {
        let d = Data(frame)
        guard let (body, tag, nonce, clear) = Dave.parse(d) else { return passthrough || d == Dave.silence || epochs.contains { $0.retired != nil } && sending == nil ? d : nil }
        epochs.removeAll { ($0.retired.map { -$0.timeIntervalSinceNow } ?? 0) > 10 && $0 !== sending }
        var aad = Data(), cipher = Data(), at = 0
        for r in clear { cipher += body[at..<r.lowerBound]; aad += body[r]; at = r.upperBound }
        cipher += body[at...]
        let iv = Data(count: 8) + withUnsafeBytes(of: nonce.littleEndian) { Data($0) }
        for e in epochs {
            guard let key = e.key(sender, nonce >> 24), let text = Dave.open(cipher, tag, key, iv, aad) else { continue }
            if clear.isEmpty { return text }
            var out = Data(capacity: body.count), from = 0
            at = 0
            for r in clear { let k = r.lowerBound - at; out += text[from..<from + k]; from += k; out += body[r]; at = r.upperBound }
            return out + text[from...]
        }
        return passthrough && epochs.isEmpty ? d : nil
    }

    private static func parse(_ d: Data) -> (Data, Data, UInt32, [Range<Int>])? {
        let n = d.count
        guard n > 11, d[n - 1] == 0xFA, d[n - 2] == 0xFA else { return nil }
        let size = Int(d[n - 3])
        guard size >= 12, size <= n else { return nil }
        let body = n - size, end = n - 3
        var i = body + 8
        func leb() -> Int? {
            var v = 0, shift = 0
            while i < end, shift < 35 { let b = Int(d[i]); i += 1; v |= (b & 0x7F) << shift; if b < 0x80 { return v }; shift += 7 }
            return nil
        }
        guard let nonce = leb(), nonce <= UInt32.max else { return nil }
        var clear: [Range<Int>] = [], last = 0
        while i < end {
            guard let o = leb(), let k = leb(), o >= last, o + k <= body else { return nil }
            clear.append(o..<o + k)
            last = o + k
        }
        return (Data(d[..<body]), Data(d[body..<body + 8]), UInt32(nonce), clear)
    }

    /// CryptoKit insists on 16-byte tags and these are 8 bytes long. So: decrypt with plain counter
    /// mode, seal the result again, and see if the first half of that tag matches.
    private static func open(_ cipher: Data, _ tag: Data, _ key: Data, _ iv: Data, _ aad: Data) -> Data? {
        var c: CCCryptorRef?
        let counter = [UInt8](iv) + [0, 0, 0, 2]
        guard key.withUnsafeBytes({ CCCryptorCreateWithMode(CCOperation(kCCDecrypt), CCMode(kCCModeCTR), CCAlgorithm(kCCAlgorithmAES), CCPadding(ccNoPadding), counter, $0.baseAddress, 16, nil, 0, 0, 0, &c) }) == kCCSuccess, let c else { return nil }
        defer { CCCryptorRelease(c) }
        var text = Data(count: cipher.count), moved = 0
        let size = cipher.count
        let ok = text.withUnsafeMutableBytes { o in cipher.withUnsafeBytes { CCCryptorUpdate(c, $0.baseAddress, size, o.baseAddress, size, &moved) } }
        guard ok == kCCSuccess || size == 0, let n = try? AES.GCM.Nonce(data: iv), let again = try? AES.GCM.seal(text, using: SymmetricKey(data: key), nonce: n, authenticating: aad) else { return nil }
        return zip(again.tag, tag).reduce(0) { $0 | $1.0 ^ $1.1 } == 0 ? text : nil
    }
}
