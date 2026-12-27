#if DEBUG
import CryptoKit
import Foundation

/// `Macord --selftest`, in debug builds. The Command Line Tools don't come with XCTest.
enum SelfTest {
    private static var failures = 0
    private static func check(_ ok: Bool, _ what: String) { print(ok ? "  ok    \(what)" : "  FAIL  \(what)"); if !ok { failures += 1 } }
    private static func hex(_ s: String) -> Data { var d = Data(), i = s.startIndex; while i < s.endIndex { let j = s.index(i, offsetBy: 2); d.append(UInt8(s[i..<j], radix: 16)!); i = j }; return d }

    static func run() -> Never {
        setvbuf(stdout, nil, _IONBF, 0)
        parsing()
        calls()
        print(failures == 0 ? "All passed." : "\(failures) failed.")
        exit(failures == 0 ? 0 : 1)
    }

    private static func parsing() {
        print("JSON")
        let j = JSON.parse(#"{"a":[1,2.5,-3],"b":{"c":"caf\u00e9 \ud83d\udd25"},"id":"123456789012345678","n":null,"t":true}"#)
        check(j["a"].map { $0.double ?? 0 } == [1, 2.5, -3], "numbers")
        check(j["b"]["c"].text == "café 🔥", "escapes and surrogate pairs")
        check(j["id"].id == 123456789012345678, "snowflakes")
        check(!j["n"].exists && j["t"].bool && !j["zz"].exists, "null, true and missing")

        print("Emoji")
        check(Twemoji.url("🔥").hasSuffix("/1f525.png") && Twemoji.url("❤️").hasSuffix("/2764.png") && Twemoji.url("🏳️‍🌈").hasSuffix("/1f3f3-fe0f-200d-1f308.png"), "file names")
        check("🔥".first!.isEmoji && "1️⃣".first!.isEmoji && !"1".first!.isEmoji && !"é".first!.isEmoji, "what counts as one")
    }

    /// Plays Discord's voice server: proposes members and lets the first commit win.
    private final class Server {
        let key = P256.Signing.PrivateKey()
        let group: Data
        var epoch: UInt64 = 0
        var leaves: [Snowflake?] = []
        init(_ g: Snowflake) { group = Data().u64(g) }
        var package: Data { Data().vector(key.publicKey.x963Representation).u16(1).vector(Data("server".utf8)) }

        private func proposal(_ body: Data) -> Data {
            let framed = Data().u16(1).u16(1).vector(group).u64(epoch).u8(2).u32(0).vector(Data()).u8(2) + body
            return framed.vector(try! MLS.sign(key, "FramedContentTBS", framed))
        }
        func add(_ package: Data) -> Data { proposal(Data().u16(1) + package.dropFirst(4)) }
        func remove(_ u: Snowflake) -> Data { proposal(Data().u16(3).u32(UInt32(leaves.firstIndex(of: u)!))) }
        static func message(_ list: [Data]) -> Data { Data([0]).vector(list.reduce(Data(), +)) }
        static func split(_ d: Data) -> (Data, Data) { var r = MLS.Reader(d); _ = try! MLS.Message(&r); return (r.since(0), r.rest) }
    }

    private static func calls() {
        print("Encrypted calls")
        // RFC 9180, appendix A.3.1.
        let k = try? MLS.keyPair(hex("4270e54ffd08d79d5928020af4686d8f6b7d35dbe470265f1f5aa22816ce860e"))
        check(k?.rawRepresentation == hex("4995788ef4b9d6132b249ce59a77281493eb39af373d236a1fe415cb0c2d7beb"), "key derivation matches RFC 9180")

        let server = Server(77)
        var people: [Snowflake: Dave] = [:], packages: [Snowflake: Data] = [:]
        func arrive(_ u: Snowflake) {
            people[u] = Dave(user: u, group: 77, signer: .init())
            people[u]!.setExternal(server.package)
            packages[u] = people[u]!.keyPackage()
            for d in people.values { d.expected.formUnion(people.keys) }
        }
        /// Everybody in `members` gets the proposals; `winner`'s commit is the one that counts.
        func change(add: [Snowflake] = [], remove: [Snowflake] = [], members: [Snowflake], winner: Snowflake) -> Bool {
            let list = remove.map(server.remove) + add.map { server.add(packages[$0]!) }
            var best: Data?
            for m in members { let r = people[m]!.proposals(Server.message(list)); if m == winner { best = r } }
            guard let best else { return false }
            let (commit, welcome) = Server.split(best)
            var ok = true
            for m in members where !remove.contains(m) { if case .ready = people[m]!.commit(commit) {} else { ok = false } }
            for a in add { if case .ready = people[a]!.welcome(welcome) {} else { ok = false } }
            for r in remove { server.leaves[server.leaves.firstIndex(of: r)!] = nil }
            for a in add { if let i = server.leaves.firstIndex(of: nil) { server.leaves[i] = a } else { server.leaves.append(a) } }
            server.epoch += 1
            for d in people.values { d.execute(version: 1) }
            return ok
        }
        func talk(_ list: [Snowflake]) -> Bool {
            list.allSatisfy { a in let f = people[a]!.encrypt(Data("hello from \(a)".utf8))!; return f.count > 20 && list.allSatisfy { b in a == b || people[b]!.decrypt(f, from: a) == Data("hello from \(a)".utf8) } }
        }

        arrive(1); arrive(2)
        server.leaves = [1]
        check(change(add: [2], members: [1], winner: 1), "two people start a call")
        check(talk([1, 2]), "they hear each other")
        check(people[1]!.code != nil && people[1]!.code == people[2]!.code, "with the same verification code")
        arrive(3); arrive(4); arrive(5)
        check(change(add: [3, 4, 5], members: [1, 2], winner: 2), "three join at once")
        check(talk([1, 2, 3, 4, 5]), "everybody hears everybody")
        let gone = people[3]!, before = people[1]!.encrypt(Data("before".utf8))!
        check(change(remove: [3], members: [1, 2, 4, 5], winner: 4), "one leaves")
        check(talk([1, 2, 4, 5]), "the rest go on")
        check(gone.decrypt(people[1]!.encrypt(Data("secret".utf8))!, from: 1) == nil, "who left can't listen in")
        check(people[2]!.decrypt(before, from: 1) == Data("before".utf8), "late frames still decrypt")
        arrive(6); arrive(7)
        check(change(add: [6, 7], remove: [2], members: [1, 2, 4, 5], winner: 5), "a swap: one out, two in")
        check(talk([1, 4, 5, 6, 7]), "still talking")
        check(change(remove: [1, 5], members: [1, 4, 5, 6, 7], winner: 7), "two leave together")
        check(talk([4, 6, 7]), "still talking")
        for u: Snowflake in 10...25 { arrive(u) }
        check(change(add: Array(10...25), members: [4, 6, 7], winner: 6), "sixteen join")
        check(change(remove: [6, 12, 13, 20], members: [4, 6, 7] + Array(10...25), winner: 25), "four leave")
        check(talk([4, 7, 10, 11, 14, 15, 16, 17, 18, 19, 21, 22, 23, 24, 25]), "a crowd still talking")

        let v = people[4]!.encrypt(Data(0..<200), clear: [0..<5, 60..<70], avoidStartCodes: true)!
        check(v[0..<5] == Data(0..<5) && v[60..<70] == Data(60..<70) && v[5..<60] != Data(5..<60) && people[7]!.decrypt(v, from: 4) == Data(0..<200), "video frames with readable headers")
        var bad = v
        bad[62] ^= 1
        check(people[7]!.decrypt(bad, from: 4) == nil, "tampering is noticed")
        check(people[7]!.decrypt(Dave.silence, from: 4) == Dave.silence, "server-made silence passes")
        let stranger = Dave(user: 99, group: 77, signer: .init())
        stranger.setExternal(server.package)
        check(people[4]!.proposals(Server.message([server.add(stranger.keyPackage()!)])) == nil, "strangers are refused")
    }
}
#endif
