import Foundation

/// A parsed JSON document stored as a flat tape over the original bytes.
///
/// Values stay as byte ranges until someone asks for them, so parsing a multi-megabyte payload costs
/// 16 bytes per value instead of a tree of boxed objects. The tape and the text are both released as
/// soon as the last `JSON` referring to them goes away.
final class JSONDocument {
    enum Kind: UInt8 { case null, yes, no, number, string, escapedString, array, object }

    struct Node {
        var start: UInt32   // first byte (strings: after the quote)
        var size: UInt32    // byte length, or the number of children for containers
        var next: UInt32    // index just past this value's subtree
        var kind: Kind
    }

    /// A growable array that gives its pages back. Malloc would hold on to the many megabytes that the
    /// sign-in payload needs for a moment.
    fileprivate struct Tape {
        private(set) var count = 0
        private var room = 0
        private var p: UnsafeMutablePointer<Node>! = nil
        private static let stride = MemoryLayout<Node>.stride

        mutating func reserve(_ n: Int) {
            guard n > room else { return }
            let bytes = (n * Tape.stride + 16383) & ~16383
            let big = bytes > 64 << 10
            let q = (big ? mmap(nil, bytes, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0) : malloc(n * Tape.stride))!
            precondition(q != MAP_FAILED)
            if count > 0 { memcpy(q, p, count * Tape.stride) }
            let kept = count
            free()
            count = kept
            p = q.assumingMemoryBound(to: Node.self)
            room = big ? bytes / Tape.stride : n
            size = big ? bytes : 0
        }
        /// Mapped bytes, or zero when it came from malloc.
        private var size = 0

        mutating func append(_ n: Node) {
            if count == room { reserve(room * 2) }
            p[count] = n
            count += 1
        }
        subscript(i: Int) -> Node {
            @inline(__always) get { p[i] }
            @inline(__always) nonmutating _modify { yield &p[i] }
        }
        mutating func free() {
            if let p { if size > 0 { munmap(p, size) } else { Darwin.free(p) } }
            p = nil; room = 0; count = 0; size = 0
        }
    }

    fileprivate let bytes: UnsafeMutableRawBufferPointer
    fileprivate let count: Int
    fileprivate var nodes = Tape()

    init?(copying data: UnsafeRawBufferPointer) {
        // mmap rather than malloc: the pages go straight back to the system on release.
        count = data.count
        let size = max(data.count, 1)
        guard let p = mmap(nil, size, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0), p != MAP_FAILED else { return nil }
        bytes = UnsafeMutableRawBufferPointer(start: p, count: size)
        if data.count > 0 { bytes.copyMemory(from: data) }
        guard parse() else { return nil }
    }

    /// Takes ownership of an mmap'd buffer.
    init?(adopting buffer: UnsafeMutableRawBufferPointer, count: Int) {
        bytes = buffer
        self.count = count
        guard parse() else { return nil }
    }

    deinit { munmap(bytes.baseAddress!, bytes.count); nodes.free() }

    var root: JSON { JSON(doc: self, index: 0) }

    private func parse() -> Bool {
        nodes.reserve(max(16, count / 14))
        let p = bytes.bindMemory(to: UInt8.self)
        let end = count
        var i = 0
        var stack: [Int] = []
        stack.reserveCapacity(32)
        var expectKey = false

        @inline(__always) func skip() {
            while i < end, p[i] <= 0x20 { i += 1 }
        }

        while true {
            skip()
            guard i < end else { return false }
            let c = p[i]

            // Close a container.
            if c == 0x7D || c == 0x5D {
                guard let top = stack.popLast() else { return false }
                nodes[top].next = UInt32(nodes.count)
                i += 1
            } else {
                if !stack.isEmpty, !expectKey || nodes[stack.last!].kind == .array { nodes[stack.last!].size += 1 }
                switch c {
                case 0x22:
                    i += 1
                    let s = i
                    var escaped = false
                    while i < end, p[i] != 0x22 {
                        if p[i] == 0x5C { escaped = true; i += 1 }
                        i += 1
                    }
                    guard i < end else { return false }
                    nodes.append(Node(start: UInt32(s), size: UInt32(i - s), next: UInt32(nodes.count + 1), kind: escaped ? .escapedString : .string))
                    i += 1
                case 0x7B, 0x5B:
                    let isObject = c == 0x7B
                    nodes.append(Node(start: UInt32(i), size: 0, next: 0, kind: isObject ? .object : .array))
                    stack.append(nodes.count - 1)
                    i += 1
                    expectKey = isObject
                    continue
                case 0x74, 0x66, 0x6E:
                    let len = c == 0x66 ? 5 : 4
                    guard i + len <= end else { return false }
                    nodes.append(Node(start: UInt32(i), size: UInt32(len), next: UInt32(nodes.count + 1), kind: c == 0x74 ? .yes : c == 0x66 ? .no : .null))
                    i += len
                case 0x2D, 0x30...0x39:
                    let s = i
                    i += 1
                    while i < end {
                        let d = p[i]
                        guard (d >= 0x30 && d <= 0x39) || d == 0x2E || d == 0x2B || d == 0x2D || d == 0x65 || d == 0x45 else { break }
                        i += 1
                    }
                    nodes.append(Node(start: UInt32(s), size: UInt32(i - s), next: UInt32(nodes.count + 1), kind: .number))
                default:
                    return false
                }
            }

            // What follows a value: a separator, a colon, a closing bracket or the end.
            skip()
            guard let top = stack.last else { return i >= end }
            guard i < end else { return false }
            switch p[i] {
            case 0x3A: i += 1; expectKey = false
            case 0x2C: i += 1; expectKey = nodes[top].kind == .object
            case 0x7D, 0x5D: expectKey = false
            default: return false
            }
        }
    }
}

/// A cheap handle to one value inside a `JSONDocument`. Missing keys give a `JSON` that is null.
struct JSON: Sequence {
    fileprivate let doc: JSONDocument?
    fileprivate let index: Int

    static let null = JSON(doc: nil, index: 0)

    static func parse(_ data: Data) -> JSON {
        data.withUnsafeBytes { JSONDocument(copying: $0)?.root ?? .null }
    }

    static func parse(_ text: String) -> JSON { parse(Data(text.utf8)) }

    private var node: JSONDocument.Node? { doc?.nodes[index] }

    var exists: Bool { if let k = node?.kind { return k != .null } else { return false } }
    /// True when the key was sent at all, even as `null`.
    var isPresent: Bool { doc != nil }
    var isArray: Bool { node?.kind == .array }
    var isObject: Bool { node?.kind == .object }
    var count: Int { guard let n = node, n.kind == .array || n.kind == .object else { return 0 }; return Int(n.size) }

    subscript(key: StaticString) -> JSON {
        guard let doc, doc.nodes[index].kind == .object else { return .null }
        let length = key.utf8CodeUnitCount
        let base = doc.bytes.baseAddress!
        var i = index + 1
        let end = Int(doc.nodes[index].next)
        while i < end {
            let k = doc.nodes[i]
            if Int(k.size) == length, memcmp(base + Int(k.start), key.utf8Start, length) == 0 { return JSON(doc: doc, index: i + 1) }
            i = Int(doc.nodes[i + 1].next)
        }
        return .null
    }

    subscript(position: Int) -> JSON {
        guard isArray else { return .null }
        for (n, v) in enumerated() where n == position { return v }
        return .null
    }

    /// Array elements.
    func makeIterator() -> AnyIterator<JSON> {
        guard let doc, doc.nodes[index].kind == .array else { return AnyIterator { nil } }
        var i = index + 1
        let end = Int(doc.nodes[index].next)
        return AnyIterator {
            guard i < end else { return nil }
            defer { i = Int(doc.nodes[i].next) }
            return JSON(doc: doc, index: i)
        }
    }

    /// Object members.
    func forEachMember(_ body: (String, JSON) -> Void) {
        guard let doc, doc.nodes[index].kind == .object else { return }
        var i = index + 1
        let end = Int(doc.nodes[index].next)
        while i < end {
            body(JSON(doc: doc, index: i).string ?? "", JSON(doc: doc, index: i + 1))
            i = Int(doc.nodes[i + 1].next)
        }
    }

    var string: String? {
        guard let doc, let n = node else { return nil }
        let raw = UnsafeRawBufferPointer(start: doc.bytes.baseAddress! + Int(n.start), count: Int(n.size))
        switch n.kind {
        case .string, .number: return String(decoding: raw, as: UTF8.self)
        case .escapedString: return JSON.unescape(raw)
        default: return nil
        }
    }

    var text: String { string ?? "" }

    /// Reads integers and stringified snowflakes without building a `String`.
    var uint: UInt64? {
        guard let doc, let n = node, n.kind == .string || n.kind == .number, n.size > 0 else { return nil }
        let p = doc.bytes.baseAddress! + Int(n.start)
        var value: UInt64 = 0
        for i in 0..<Int(n.size) {
            let c = p.load(fromByteOffset: i, as: UInt8.self)
            guard c >= 0x30, c <= 0x39 else { return i > 0 && c == 0x2E ? value : nil }
            value = value &* 10 &+ UInt64(c - 0x30)
        }
        return value
    }

    var id: Snowflake { uint ?? 0 }

    var int: Int? {
        guard let n = node, n.kind == .number || n.kind == .string else { return nil }
        if let u = uint { return Int(truncatingIfNeeded: u) }
        return double.map { Int($0) }
    }

    var double: Double? { string.flatMap(Double.init) }

    var bool: Bool { node?.kind == .yes }

    private static func unescape(_ raw: UnsafeRawBufferPointer) -> String {
        var out: [UInt8] = []
        out.reserveCapacity(raw.count)
        var i = 0
        func hex(_ at: Int) -> UInt32 {
            var v: UInt32 = 0
            for k in at..<Swift.min(at + 4, raw.count) {
                let c = raw[k]
                v <<= 4
                switch c {
                case 0x30...0x39: v |= UInt32(c - 0x30)
                case 0x41...0x46: v |= UInt32(c - 0x41 + 10)
                case 0x61...0x66: v |= UInt32(c - 0x61 + 10)
                default: break
                }
            }
            return v
        }
        while i < raw.count {
            let c = raw[i]
            guard c == 0x5C, i + 1 < raw.count else { out.append(c); i += 1; continue }
            i += 1
            switch raw[i] {
            case 0x6E: out.append(0x0A)
            case 0x74: out.append(0x09)
            case 0x72: out.append(0x0D)
            case 0x62: out.append(0x08)
            case 0x66: out.append(0x0C)
            case 0x75:
                var u = hex(i + 1)
                i += 4
                if u >= 0xD800, u < 0xDC00, i + 6 < raw.count, raw[i + 1] == 0x5C, raw[i + 2] == 0x75 {
                    let low = hex(i + 3)
                    if low >= 0xDC00, low < 0xE000 {
                        u = 0x10000 + ((u - 0xD800) << 10) + (low - 0xDC00)
                        i += 6
                    }
                }
                out.append(contentsOf: Array(String(Unicode.Scalar(u) ?? "\u{FFFD}").utf8))
            default: out.append(raw[i])
            }
            i += 1
        }
        return String(decoding: out, as: UTF8.self)
    }
}
