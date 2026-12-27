import CryptoKit
import Foundation

/// The parts of Messaging Layer Security (RFC 9420) that Discord's end-to-end encrypted calls use:
/// one ciphersuite (P-256, AES-128-GCM, SHA-256), basic credentials, and changes proposed by the server.
enum MLS {
    enum Failure: Error { case malformed, unsupported, invalid(String), notForUs }

    static let version: UInt16 = 1, suite: UInt16 = 2
    static let secretSize = 32

    // MARK: Encoding

    struct Reader {
        let d: Data
        private(set) var i: Int
        init(_ d: Data) { self.d = d; i = d.startIndex }
        var isAtEnd: Bool { i >= d.endIndex }
        var rest: Data { Data(d[i...]) }
        /// Everything read since `mark`.
        func since(_ mark: Int) -> Data { Data(d[mark..<i]) }

        mutating func bytes(_ n: Int) throws -> Data {
            guard n >= 0, d.endIndex - i >= n else { throw Failure.malformed }
            defer { i += n }
            return Data(d[i..<i + n])
        }
        private mutating func number(_ n: Int) throws -> UInt64 { try bytes(n).reduce(0) { $0 << 8 | UInt64($1) } }
        mutating func u8() throws -> UInt8 { UInt8(try number(1)) }
        mutating func u16() throws -> UInt16 { UInt16(try number(2)) }
        mutating func u32() throws -> UInt32 { UInt32(try number(4)) }
        mutating func u64() throws -> UInt64 { try number(8) }
        mutating func vector() throws -> Data {
            let first = try u8()
            var n = Int(first & 0x3F)
            switch first >> 6 {
            case 0: break
            case 1: n = n << 8 | Int(try u8())
            case 2: for _ in 0..<3 { n = n << 8 | Int(try u8()) }
            default: throw Failure.malformed
            }
            return try bytes(n)
        }
        mutating func optional() throws -> Bool {
            switch try u8() { case 0: false; case 1: true; default: throw Failure.malformed }
        }
        /// The items of a vector.
        mutating func list<T>(_ read: (inout Reader) throws -> T) throws -> [T] {
            var r = Reader(try vector()), out: [T] = []
            while !r.isAtEnd { out.append(try read(&r)) }
            return out
        }
    }

    // MARK: Primitives

    static func hash(_ d: Data) -> Data { Data(SHA256.hash(data: d)) }
    static func mac(_ key: Data, _ d: Data) -> Data { Data(HMAC<SHA256>.authenticationCode(for: d, using: SymmetricKey(data: key))) }
    static func extract(salt: Data, _ ikm: Data) -> Data { Data(HKDF<SHA256>.extract(inputKeyMaterial: SymmetricKey(data: ikm), salt: salt)) }
    static func expand(_ prk: Data, _ info: Data, _ n: Int) -> Data { HKDF<SHA256>.expand(pseudoRandomKey: prk, info: info, outputByteCount: n).withUnsafeBytes { Data($0) } }

    private static func labelled(_ label: String, _ context: Data) -> Data { Data().vector(Data(("MLS 1.0 " + label).utf8)).vector(context) }
    static func expand(_ secret: Data, label: String, _ context: Data, _ n: Int = secretSize) -> Data { expand(secret, Data().u16(UInt16(n)) + labelled(label, context), n) }
    static func derive(_ secret: Data, _ label: String) -> Data { expand(secret, label: label, Data()) }
    static func reference(_ label: String, _ value: Data) -> Data { hash(Data().vector(Data(("MLS 1.0 " + label + " Reference").utf8)).vector(value)) }

    static func sign(_ key: P256.Signing.PrivateKey, _ label: String, _ content: Data) throws -> Data { try key.signature(for: labelled(label, content)).derRepresentation }
    static func verify(_ key: Data, _ label: String, _ content: Data, _ signature: Data) -> Bool {
        guard let k = try? P256.Signing.PublicKey(x963Representation: key), let s = try? P256.Signing.ECDSASignature(derRepresentation: signature) else { return false }
        return k.isValidSignature(s, for: labelled(label, content))
    }

    typealias PrivateKey = P256.KeyAgreement.PrivateKey
    private static let hpke = HPKE.Ciphersuite(kem: .P256_HKDF_SHA256, kdf: .HKDF_SHA256, aead: .AES_GCM_128)

    static func seal(_ key: Data, _ label: String, _ context: Data, _ text: Data) throws -> Data {
        var s = try HPKE.Sender(recipientKey: try P256.KeyAgreement.PublicKey(x963Representation: key), ciphersuite: hpke, info: labelled(label, context))
        let c = try s.seal(text)
        return Data().vector(s.encapsulatedKey).vector(c)
    }
    static func open(_ key: PrivateKey, _ label: String, _ context: Data, _ box: (Data, Data)) throws -> Data {
        var r = try HPKE.Recipient(privateKey: key, ciphersuite: hpke, info: labelled(label, context), encapsulatedKey: box.0)
        return try r.open(box.1)
    }

    /// DeriveKeyPair from RFC 9180, section 7.1.3.
    static func keyPair(_ ikm: Data) throws -> PrivateKey {
        let suite = Data("HPKE-v1KEM".utf8) + Data([0, 0x10])
        let prk = extract(salt: Data(), suite + Data("dkp_prk".utf8) + ikm)
        for n in 0..<255 {
            if let k = try? PrivateKey(rawRepresentation: expand(prk, Data([0, 32]) + suite + Data("candidate".utf8) + Data([UInt8(n)]), 32)) { return k }
        }
        throw Failure.invalid("no key")
    }

    static func aes(open box: Data, _ key: Data, _ nonce: Data) throws -> Data {
        guard box.count >= 16 else { throw Failure.malformed }
        return try AES.GCM.open(.init(nonce: .init(data: nonce), ciphertext: box.dropLast(16), tag: box.suffix(16)), using: SymmetricKey(data: key))
    }
    static func aes(seal text: Data, _ key: Data, _ nonce: Data) throws -> Data {
        let b = try AES.GCM.seal(text, using: SymmetricKey(data: key), nonce: .init(data: nonce))
        return b.ciphertext + b.tag
    }

    // MARK: Leaves and key packages

    struct Leaf: Equatable {
        var raw: Data
        var encryptionKey: Data, signatureKey: Data, identity: Data
        var source: UInt8
        var parentHash = Data()
        private var unsigned: Data, signature: Data

        init(_ r: inout Reader) throws {
            let start = r.i
            encryptionKey = try r.vector()
            signatureKey = try r.vector()
            guard try r.u16() == 1 else { throw Failure.unsupported }
            identity = try r.vector()
            for _ in 0..<5 { _ = try r.vector() }
            source = try r.u8()
            switch source {
            case 1: _ = try r.bytes(16)
            case 2: break
            case 3: parentHash = try r.vector()
            default: throw Failure.malformed
            }
            _ = try r.vector()
            unsigned = r.since(start)
            signature = try r.vector()
            raw = r.since(start)
        }

        /// `place` is the group and position, which leaves made by a commit are tied to.
        init(encryptionKey e: Data, signer: P256.Signing.PrivateKey, identity: Data, parentHash: Data? = nil, place: Data = Data()) throws {
            let u16s = { (l: [UInt16]) in Data().vector(l.reduce(Data()) { $0.u16($1) }) }
            encryptionKey = e
            signatureKey = signer.publicKey.x963Representation
            self.identity = identity
            var d = Data().vector(e).vector(signatureKey).u16(1).vector(identity)
            d += u16s([version]) + u16s([suite]) + u16s([]) + u16s([]) + u16s([1])
            if let parentHash { source = 3; self.parentHash = parentHash; d = d.u8(3).vector(parentHash) } else { source = 1; d = d.u8(1).u64(0).u64(.max) }
            unsigned = d.vector(Data())
            signature = try sign(signer, "LeafNodeTBS", unsigned + place)
            raw = unsigned.vector(signature)
        }

        func isValid(group: Data, index: Int) -> Bool { verify(signatureKey, "LeafNodeTBS", unsigned + (source == 1 ? Data() : Data().vector(group).u32(UInt32(index))), signature) }
    }

    struct KeyPackage {
        var raw: Data, initKey: Data, leaf: Leaf
        var reference: Data { MLS.reference("KeyPackage", raw) }

        init(_ r: inout Reader) throws {
            let start = r.i
            guard try r.u16() == version, try r.u16() == suite else { throw Failure.unsupported }
            initKey = try r.vector()
            leaf = try Leaf(&r)
            _ = try r.vector()
            let unsigned = r.since(start)
            let signature = try r.vector()
            raw = r.since(start)
            guard leaf.source == 1, leaf.encryptionKey != initKey, leaf.isValid(group: Data(), index: 0), verify(leaf.signatureKey, "KeyPackageTBS", unsigned, signature) else { throw Failure.invalid("key package") }
        }

        init(initKey: Data, leaf: Leaf, signer: P256.Signing.PrivateKey) throws {
            self.initKey = initKey
            self.leaf = leaf
            let unsigned = Data().u16(version).u16(suite).vector(initKey) + leaf.raw + Data().vector(Data())
            raw = unsigned.vector(try sign(signer, "KeyPackageTBS", unsigned))
        }
    }

    // MARK: The ratchet tree

    struct Parent: Equatable {
        var encryptionKey: Data, hash: Data, unmerged: [Int]
        var raw: Data { Data().vector(encryptionKey).vector(hash).vector(unmerged.reduce(Data()) { $0.u32(UInt32($1)) }) }
    }

    /// Leaves sit at even positions, parents at odd ones. The number of leaves is always a power of two.
    struct Tree {
        enum Node: Equatable { case leaf(Leaf), parent(Parent) }
        private(set) var nodes: [Node?]

        init(_ l: Leaf) { nodes = [.leaf(l)] }

        init(_ d: Data) throws {
            var r = Reader(d)
            nodes = try r.list { r in
                guard try r.optional() else { return nil }
                switch try r.u8() {
                case 1: return .leaf(try Leaf(&r))
                case 2: return .parent(Parent(encryptionKey: try r.vector(), hash: try r.vector(), unmerged: try r.list { Int(try $0.u32()) }))
                default: throw Failure.malformed
                }
            }
            guard let last = nodes.last, last != nil, nodes.count < 1 << 16 else { throw Failure.malformed }
            for (i, n) in nodes.enumerated() { if let n { switch n { case .leaf: if i & 1 == 1 { throw Failure.malformed }; case .parent: if i & 1 == 0 { throw Failure.malformed } } } }
            var width = 1
            while width < nodes.count { width = width * 2 + 1 }
            nodes += [Node?](repeating: nil, count: width - nodes.count)
        }

        var raw: Data {
            var list = nodes[...]
            while let l = list.last, l == nil { list = list.dropLast() }
            return Data().vector(list.reduce(Data()) { d, n in
                switch n { case nil: d.u8(0); case .leaf(let l): d.u8(1).u8(1) + l.raw; case .parent(let p): d.u8(1).u8(2) + p.raw }
            })
        }

        var leafCount: Int { (nodes.count + 1) / 2 }
        var root: Int { nodes.count / 2 }
        func leaf(_ i: Int) -> Leaf? { if i >= 0, i * 2 < nodes.count, case .leaf(let l) = nodes[i * 2] { l } else { nil } }
        func parent(_ x: Int) -> Parent? { if case .parent(let p) = nodes[x] { p } else { nil } }
        var leaves: [(Int, Leaf)] { (0..<leafCount).compactMap { i in leaf(i).map { (i, $0) } } }

        static func level(_ x: Int) -> Int { x & 1 == 0 ? 0 : (~x).trailingZeroBitCount }
        static func left(_ x: Int) -> Int { x ^ (1 << (level(x) - 1)) }
        static func right(_ x: Int) -> Int { x ^ (3 << (level(x) - 1)) }
        static func above(_ x: Int) -> Int { let k = level(x); return (x | 1 << k) ^ ((x >> (k + 1) & 1) << (k + 1)) }
        static func sibling(_ x: Int) -> Int { let p = above(x); return x < p ? right(p) : left(p) }
        /// Whether node `x` is `top` or below it.
        static func isUnder(_ x: Int, _ top: Int) -> Bool { let k = level(top); return x >= top - (1 << k) + 1 && x <= top + (1 << k) - 1 }

        /// From just above a leaf to the root.
        func path(_ leaf: Int) -> [Int] {
            var out: [Int] = [], x = leaf * 2
            while x != root { x = Tree.above(x); out.append(x) }
            return out
        }

        func resolution(_ x: Int) -> [Int] {
            switch nodes[x] {
            case .leaf: [x]
            case .parent(let p): [x] + p.unmerged.map { $0 * 2 }
            case nil: Tree.level(x) == 0 ? [] : resolution(Tree.left(x)) + resolution(Tree.right(x))
            }
        }

        /// The path without the nodes that have nobody on the other side, with the child on that other side.
        func filteredPath(_ leaf: Int) -> [(node: Int, other: Int)] {
            var out: [(Int, Int)] = [], x = leaf * 2
            while x != root {
                let o = Tree.sibling(x)
                x = Tree.above(x)
                if !resolution(o).isEmpty { out.append((x, o)) }
            }
            return out
        }

        mutating func add(_ l: Leaf) -> Int {
            var i = 0
            while leaf(i) != nil { i += 1 }
            if i >= leafCount { nodes += [Node?](repeating: nil, count: nodes.count + 1) }
            nodes[i * 2] = .leaf(l)
            for x in path(i) { if var p = parent(x) { p.unmerged = (p.unmerged + [i]).sorted(); nodes[x] = .parent(p) } }
            return i
        }

        mutating func remove(_ i: Int) throws {
            guard leaf(i) != nil else { throw Failure.invalid("removing nobody") }
            blankPath(i)
            nodes[i * 2] = nil
            while nodes.count > 1, (leafCount / 2..<leafCount).allSatisfy({ leaf($0) == nil }) { nodes = Array(nodes[..<(nodes.count / 2)]) }
        }

        mutating func blankPath(_ i: Int) { for x in path(i) { nodes[x] = nil } }
        mutating func set(_ x: Int, _ n: Node) { nodes[x] = n }

        /// `without` leaves out members who joined below a parent after it was made.
        func hash(_ x: Int, without: Set<Int> = []) -> Data {
            if Tree.level(x) == 0 {
                let l = without.contains(x / 2) ? nil : leaf(x / 2)
                return MLS.hash(Data().u8(1).u32(UInt32(x / 2)) + (l.map { Data([1]) + $0.raw } ?? Data([0])))
            }
            var p = parent(x)
            if !without.isEmpty { p?.unmerged.removeAll(where: without.contains) }
            return MLS.hash(Data().u8(2) + (p.map { Data([1]) + $0.raw } ?? Data([0])) + Data().vector(hash(Tree.left(x), without: without)).vector(hash(Tree.right(x), without: without)))
        }

        func parentHash(_ x: Int, other: Int) -> Data {
            guard let p = parent(x) else { return Data() }
            return MLS.hash(Data().vector(p.encryptionKey).vector(p.hash).vector(hash(other, without: Set(p.unmerged))))
        }

        /// Puts new keys on a member's path. Returns the hash that ties the member's leaf to them.
        mutating func merge(_ keys: [Data], from leaf: Int) throws -> Data {
            let path = filteredPath(leaf)
            guard keys.count == path.count else { throw Failure.invalid("path length") }
            blankPath(leaf)
            var h = Data()
            for (k, (x, other)) in zip(keys, path).reversed() {
                nodes[x] = .parent(Parent(encryptionKey: k, hash: h, unmerged: []))
                h = parentHash(x, other: other)
            }
            return h
        }

        /// Checks a tree somebody else handed us.
        func check(group: Data) throws {
            var keys = Set<Data>(), people = Set<Data>()
            for (i, l) in leaves {
                guard l.isValid(group: group, index: i), keys.insert(l.encryptionKey).inserted, people.insert(l.identity).inserted else { throw Failure.invalid("leaf") }
            }
            for x in stride(from: 1, to: nodes.count, by: 2) {
                guard let p = parent(x) else { continue }
                guard keys.insert(p.encryptionKey).inserted, p.unmerged.allSatisfy({ leaf($0) != nil && Tree.isUnder($0 * 2, x) }) else { throw Failure.invalid("parent") }
                let l = Tree.left(x), r = Tree.right(x)
                let chained = [(l, r), (r, l)].contains { child, other in
                    let h = parentHash(x, other: other)
                    return resolution(child).contains { n in switch nodes[n] { case .leaf(let l): l.source == 3 && l.parentHash == h; case .parent(let q): q.hash == h; case nil: false } }
                }
                guard chained else { throw Failure.invalid("parent hash") }
            }
        }
    }

    // MARK: Messages

    struct Proposal {
        enum Kind { case add(KeyPackage), remove(Int) }
        var kind: Kind
        var reference: Data

        init(_ content: Data, reference: Data) throws {
            var r = Reader(content)
            switch try r.u16() {
            case 1: kind = .add(try KeyPackage(&r))
            case 3: kind = .remove(Int(try r.u32()))
            default: throw Failure.unsupported
            }
            guard r.isAtEnd else { throw Failure.malformed }
            self.reference = reference
        }
    }

    struct Message {
        var group: Data, epoch: UInt64
        var member: Int?, external: Int?
        var type: UInt8
        var framed: Data                // everything the signature covers, bar the group context
        var content: Data
        var signature: Data
        var confirmation = Data(), membership = Data()

        init(_ r: inout Reader) throws {
            let start = r.i
            guard try r.u16() == version, try r.u16() == 1 else { throw Failure.unsupported }
            group = try r.vector()
            epoch = try r.u64()
            switch try r.u8() {
            case 1: member = Int(try r.u32())
            case 2: external = Int(try r.u32())
            default: throw Failure.unsupported
            }
            _ = try r.vector()
            type = try r.u8()
            let from = r.i
            switch type {
            case 2:
                switch try r.u16() { case 1: _ = try KeyPackage(&r); case 3: _ = try r.u32(); default: throw Failure.unsupported }
            case 3:
                _ = try r.vector()
                if try r.optional() { _ = try Leaf(&r); _ = try r.vector() }
            default: throw Failure.unsupported
            }
            content = r.since(from)
            framed = r.since(start)
            signature = try r.vector()
            if type == 3 { confirmation = try r.vector() }
            if member != nil { membership = try r.vector() }
        }

        init(commit content: Data, group: Data, epoch: UInt64, member: Int) {
            self.group = group; self.epoch = epoch; self.member = member; type = 3; self.content = content; signature = Data()
            framed = Data().u16(version).u16(1).vector(group).u64(epoch).u8(1).u32(UInt32(member)).vector(Data()).u8(3) + content
        }

        private var auth: Data { type == 3 ? Data().vector(signature).vector(confirmation) : Data().vector(signature) }
        var raw: Data { framed + auth + (member != nil ? Data().vector(membership) : Data()) }
        /// The authenticated content: the message without the version and membership tag.
        var reference: Data { MLS.reference("Proposal", Data(framed.dropFirst(2)) + auth) }
        func membershipTag(_ key: Data, _ context: Data) -> Data { mac(key, framed + context + auth) }
        var transcript: Data { Data(framed.dropFirst(2)).vector(signature) }
    }

    // MARK: The group

    struct Secrets {
        var joiner: Data, welcome: Data, exporter: Data, confirm: Data, membership: Data, initial: Data, authenticator: Data

        init(joiner j: Data, context: Data) {
            let i = extract(salt: j, Data(count: secretSize))
            self.init(joiner: j, welcome: derive(i, "welcome"), epoch: expand(i, label: "epoch", context))
        }
        init(epoch: Data) { self.init(joiner: Data(), welcome: Data(), epoch: epoch) }
        private init(joiner: Data, welcome: Data, epoch e: Data) {
            self.joiner = joiner; self.welcome = welcome
            exporter = derive(e, "exporter"); confirm = derive(e, "confirm"); membership = derive(e, "membership"); initial = derive(e, "init"); authenticator = derive(e, "authentication")
        }
    }

    /// Our own half of a key package: what's needed to accept a welcome.
    struct Invitation {
        let package: KeyPackage
        let initKey: PrivateKey, leafKey: PrivateKey
        let signer: P256.Signing.PrivateKey

        init(identity: Data, signer: P256.Signing.PrivateKey) throws {
            self.signer = signer
            initKey = PrivateKey()
            leafKey = PrivateKey()
            package = try KeyPackage(initKey: initKey.publicKey.x963Representation, leaf: Leaf(encryptionKey: leafKey.publicKey.x963Representation, signer: signer, identity: identity), signer: signer)
        }
        var message: Data { Data().u16(version).u16(5) + package.raw }
    }

    struct Group {
        let id: Data
        private(set) var epoch: UInt64 = 0
        private(set) var tree: Tree
        private let extensions: Data
        private let external: Data
        private var confirmed = Data(), interim = Data()
        private(set) var secrets: Secrets
        let index: Int
        private var keys: [Int: PrivateKey]
        private let signer: P256.Signing.PrivateKey
        private(set) var proposals: [Proposal] = []

        private func context(epoch: UInt64, _ tree: Tree, _ confirmed: Data) -> Data { Data().u16(version).u16(suite).vector(id).u64(epoch).vector(tree.hash(tree.root)).vector(confirmed).vector(extensions) }
        private var context: Data { context(epoch: epoch, tree, confirmed) }

        static func externalSenders(_ raw: Data) -> Data { Data().u16(5).vector(Data().vector(raw)) }

        /// A group with only us in it.
        init(id: Data, external: Data, _ me: Invitation) {
            self.id = id
            self.external = external
            extensions = Group.externalSenders(external)
            tree = Tree(me.package.leaf)
            secrets = Secrets(epoch: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
            index = 0
            keys = [0: me.leafKey]
            signer = me.signer
            interim = hash(Data().vector(mac(secrets.confirm, Data())))
        }

        // MARK: Joining

        init(welcome d: Data, _ me: Invitation, id expected: Data, external: Data) throws {
            var r = Reader(d)
            guard try r.u16() == suite else { throw Failure.unsupported }
            let offers = try r.list { r in (try r.vector(), (try r.vector(), try r.vector())) }
            let sealed = try r.vector()
            let mine = me.package.reference
            guard let offer = offers.first(where: { $0.0 == mine }) else { throw Failure.notForUs }
            var g = Reader(try open(me.initKey, "Welcome", sealed, offer.1))
            let joiner = try g.vector()
            let path = try g.optional() ? try g.vector() : nil
            guard try g.vector().isEmpty else { throw Failure.unsupported }

            let welcome = derive(extract(salt: joiner, Data(count: secretSize)), "welcome")
            var i = Reader(try aes(open: sealed, expand(welcome, label: "key", Data(), 16), expand(welcome, label: "nonce", Data(), 12)))
            guard try i.u16() == version, try i.u16() == suite else { throw Failure.unsupported }
            let group = try i.vector()
            epoch = try i.u64()
            let treeHash = try i.vector()
            let transcript = try i.vector()
            let options = try i.vector()
            let context = i.since(i.d.startIndex)
            var found: Tree?
            _ = try i.list { (r: inout Reader) in let t = try r.u16(), v = try r.vector(); if t == 2 { found = try Tree(v) } }
            let tag = try i.vector()
            let from = Int(try i.u32())
            let unsigned = i.since(i.d.startIndex)
            let signature = try i.vector()

            guard let t = found else { throw Failure.invalid("no tree") }
            guard group == expected, options == Group.externalSenders(external) else { throw Failure.invalid("another group") }
            guard let author = t.leaf(from), verify(author.signatureKey, "GroupInfoTBS", unsigned, signature) else { throw Failure.invalid("group info signature") }
            guard t.hash(t.root) == treeHash else { throw Failure.invalid("tree hash") }
            try t.check(group: group)
            guard let at = t.leaves.first(where: { $0.1.raw == me.package.leaf.raw })?.0 else { throw Failure.notForUs }

            id = group
            extensions = options
            confirmed = transcript
            tree = t
            index = at
            self.external = external
            signer = me.signer
            keys = [at * 2: me.leafKey]
            let s = Secrets(joiner: joiner, context: context)
            secrets = s
            interim = hash(transcript.vector(tag))
            guard mac(s.confirm, transcript) == tag else { throw Failure.invalid("confirmation") }
            if let path {
                guard let x = t.path(at).first(where: { Tree.isUnder(from * 2, $0) }) else { throw Failure.malformed }
                _ = try learn(path, from: x, above: from)
            }
        }

        /// Takes a path secret and works out the private keys from there to the root.
        /// Returns the commit secret.
        private mutating func learn(_ secret: Data, from node: Int, above leaf: Int) throws -> Data {
            var s = secret
            for (x, _) in tree.filteredPath(leaf) where x == node || Tree.level(x) > Tree.level(node) {
                let k = try keyPair(derive(s, "node"))
                guard tree.parent(x)?.encryptionKey == k.publicKey.x963Representation else { throw Failure.invalid("path key") }
                keys[x] = k
                s = derive(s, "path")
            }
            return s
        }

        // MARK: Proposals

        /// Discord's server is the only one that may propose anything.
        mutating func append(_ r: inout Reader, allowed: (Data) -> Bool) throws {
            let m = try Message(&r)
            var e = Reader(external)
            guard m.group == id, m.epoch == epoch, m.external == 0, m.type == 2, verify(try e.vector(), "FramedContentTBS", m.framed, m.signature) else { throw Failure.invalid("proposal") }
            let p = try Proposal(m.content, reference: m.reference)
            if case .add(let k) = p.kind, !allowed(k.leaf.identity) { throw Failure.invalid("unexpected member") }
            if !proposals.contains(where: { $0.reference == p.reference }) { proposals.append(p) }
        }

        mutating func revoke(_ reference: Data) { proposals.removeAll { $0.reference == reference } }

        /// Applies proposals to the tree. Returns who was added, and where.
        private mutating func apply(_ list: [Proposal]) throws -> [(Int, KeyPackage)] {
            for p in list { if case .remove(let i) = p.kind {
                guard i != index else { throw Failure.notForUs }
                let gone = tree.path(i)
                try tree.remove(i)
                for x in gone { keys[x] = nil }
            } }
            var added: [(Int, KeyPackage)] = []
            for p in list { if case .add(let k) = p.kind {
                guard !tree.leaves.contains(where: { $0.1.identity == k.leaf.identity || $0.1.signatureKey == k.leaf.signatureKey }) else { throw Failure.invalid("already here") }
                added.append((tree.add(k.leaf), k))
            } }
            for x in keys.keys where x >= tree.nodes.count { keys[x] = nil }
            return added
        }

        private mutating func advance(commit: Data, _ message: Message) {
            confirmed = hash(interim + message.transcript)
            epoch += 1
            let c = context
            secrets = Secrets(joiner: expand(extract(salt: secrets.initial, commit), label: "joiner", c), context: c)
            proposals = []
        }

        // MARK: Committing

        /// Commits everything that's proposed. Returns the group as it will be, and what to send.
        func commit() throws -> (next: Group, commit: Data, welcome: Data?) {
            var g = self
            let added = try g.apply(proposals)
            var content = Data().vector(proposals.reduce(Data()) { $0.u8(2).vector($1.reference) })
            var commitSecret = Data(count: secretSize)
            var secretsByNode: [Int: Data] = [:]
            // Removing somebody means new keys for everyone who's left.
            let needsPath = proposals.contains { if case .remove = $0.kind { true } else { false } }
            if needsPath {
                let path = g.tree.filteredPath(index)
                let targets = path.map { p in g.tree.resolution(p.other).filter { x in !added.contains { $0.0 * 2 == x } } }
                var s = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
                let leafKey = try keyPair(derive(s, "node"))
                for x in g.tree.path(index) { g.keys[x] = nil }
                var publicKeys: [Data] = [], pathSecrets: [Data] = []
                for (x, _) in path {
                    s = derive(s, "path")
                    let k = try keyPair(derive(s, "node"))
                    g.keys[x] = k
                    secretsByNode[x] = s
                    pathSecrets.append(s)
                    publicKeys.append(k.publicKey.x963Representation)
                }
                commitSecret = derive(s, "path")
                let h = try g.tree.merge(publicKeys, from: index)
                let leaf = try Leaf(encryptionKey: leafKey.publicKey.x963Representation, signer: signer, identity: tree.leaf(index)!.identity, parentHash: h, place: Data().vector(id).u32(UInt32(index)))
                g.keys[index * 2] = leafKey
                g.tree.set(index * 2, .leaf(leaf))
                let provisional = context(epoch: epoch + 1, g.tree, confirmed)
                var nodes = Data()
                for (i, k) in publicKeys.enumerated() {
                    let boxes = try targets[i].reduce(Data()) { d, x in
                        let key: Data = switch g.tree.nodes[x] { case .leaf(let l): l.encryptionKey; case .parent(let p): p.encryptionKey; case nil: Data() }
                        return d + (try seal(key, "UpdatePathNode", provisional, pathSecrets[i]))
                    }
                    nodes = nodes.vector(k).vector(boxes)
                }
                content += Data([1]) + leaf.raw + Data().vector(nodes)
            } else { content += Data([0]) }

            var m = Message(commit: content, group: id, epoch: epoch, member: index)
            m.signature = try sign(signer, "FramedContentTBS", m.framed + context)
            g.advance(commit: commitSecret, m)
            m.confirmation = mac(g.secrets.confirm, g.confirmed)
            m.membership = m.membershipTag(secrets.membership, context)
            g.interim = hash(g.confirmed.vector(m.confirmation))

            guard !added.isEmpty else { return (g, m.raw, nil) }
            let unsigned = g.context.vector(Data().u16(2).vector(g.tree.raw)).vector(m.confirmation).u32(UInt32(index))
            let info = unsigned.vector(try sign(signer, "GroupInfoTBS", unsigned))
            let sealed = try aes(seal: info, expand(g.secrets.welcome, label: "key", Data(), 16), expand(g.secrets.welcome, label: "nonce", Data(), 12))
            let offers = try added.reduce(Data()) { d, a in
                var s = Data().vector(g.secrets.joiner)
                let shared = g.tree.filteredPath(index).first { Tree.isUnder(a.0 * 2, $0.node) }?.node
                if let x = shared, let p = secretsByNode[x] { s = s.u8(1).vector(p) } else { s = s.u8(0) }
                return d.vector(a.1.reference) + (try seal(a.1.initKey, "Welcome", sealed, s.vector(Data())))
            }
            return (g, m.raw, Data().u16(suite).vector(offers).vector(sealed))
        }

        /// Follows somebody else's commit.
        func following(_ raw: Data) throws -> Group {
            var r = Reader(raw)
            let m = try Message(&r)
            guard r.isAtEnd, m.group == id, m.epoch == epoch, m.type == 3, let from = m.member, from != index, let author = tree.leaf(from) else { throw Failure.invalid("commit") }
            guard m.membershipTag(secrets.membership, context) == m.membership, verify(author.signatureKey, "FramedContentTBS", m.framed + context, m.signature) else { throw Failure.invalid("commit signature") }
            var c = Reader(m.content)
            let list = try c.list { r -> Proposal in
                guard try r.u8() == 2 else { throw Failure.invalid("inline proposal") }
                let ref = try r.vector()
                guard let p = proposals.first(where: { $0.reference == ref }) else { throw Failure.invalid("unknown proposal") }
                return p
            }
            var g = self
            let added = try g.apply(list)
            guard g.tree.leaf(from) != nil else { throw Failure.invalid("removed author") }
            var commitSecret = Data(count: secretSize)
            if try c.optional() {
                let leaf = try Leaf(&c)
                let nodes = try c.list { r in (key: try r.vector(), boxes: try r.list { (try $0.vector(), try $0.vector()) }) }
                guard leaf.source == 3, leaf.identity == author.identity, leaf.signatureKey == author.signatureKey, leaf.encryptionKey != author.encryptionKey, leaf.isValid(group: id, index: from) else { throw Failure.invalid("path leaf") }
                let path = g.tree.filteredPath(from)
                let targets = path.map { p in g.tree.resolution(p.other).filter { x in !added.contains { $0.0 * 2 == x } } }
                for x in g.tree.path(from) { g.keys[x] = nil }
                guard try g.tree.merge(nodes.map(\.key), from: from) == leaf.parentHash else { throw Failure.invalid("parent hash") }
                g.tree.set(from * 2, .leaf(leaf))
                let provisional = context(epoch: epoch + 1, g.tree, confirmed)
                guard let i = path.firstIndex(where: { Tree.isUnder(index * 2, $0.other) }), nodes[i].boxes.count == targets[i].count,
                      let j = targets[i].firstIndex(where: { g.keys[$0] != nil && Tree.isUnder(index * 2, $0) }) else { throw Failure.invalid("path secret") }
                commitSecret = try g.learn(try open(g.keys[targets[i][j]]!, "UpdatePathNode", provisional, nodes[i].boxes[j]), from: path[i].node, above: from)
            } else if list.contains(where: { if case .remove = $0.kind { true } else { false } }) { throw Failure.invalid("no path") }
            g.advance(commit: commitSecret, m)
            guard mac(g.secrets.confirm, g.confirmed) == m.confirmation else { throw Failure.invalid("confirmation") }
            g.interim = hash(g.confirmed.vector(m.confirmation))
            return g
        }

        func export(_ label: String, _ context: Data, _ n: Int) -> Data { expand(derive(secrets.exporter, label), label: "exported", hash(context), n) }
        var members: [Data] { tree.leaves.map(\.1.identity) }
    }
}

extension Data {
    func u8(_ v: UInt8) -> Data { self + [v] }
    func u16(_ v: UInt16) -> Data { self + [UInt8(v >> 8), UInt8(v & 255)] }
    func u32(_ v: UInt32) -> Data { self + (0..<4).map { UInt8(truncatingIfNeeded: v >> (24 - 8 * $0)) } }
    func u64(_ v: UInt64) -> Data { self + (0..<8).map { UInt8(truncatingIfNeeded: v >> (56 - 8 * $0)) } }
    /// Appends a variable-length vector, as MLS writes them.
    func vector(_ d: Data) -> Data {
        let n = d.count
        let head: [UInt8] = n < 64 ? [UInt8(n)] : n < 16384 ? [0x40 | UInt8(n >> 8), UInt8(n & 255)] : [0x80 | UInt8(n >> 24), UInt8(n >> 16 & 255), UInt8(n >> 8 & 255), UInt8(n & 255)]
        return self + head + d
    }
}
