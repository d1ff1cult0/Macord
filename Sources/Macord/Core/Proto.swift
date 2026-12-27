import Foundation

/// Just enough protobuf to read and patch Discord's settings blobs.
struct ProtoField {
    var number: Int
    var wire: Int
    var varint: UInt64 = 0
    var data = Data()

    var message: [ProtoField] { ProtoField.parse(data) }
    var string: String { String(decoding: data, as: UTF8.self) }

    static func parse(_ data: Data) -> [ProtoField] {
        var out: [ProtoField] = []
        let b = [UInt8](data)
        var i = 0
        func varint() -> UInt64 {
            var v: UInt64 = 0, shift: UInt64 = 0
            while i < b.count {
                let c = b[i]; i += 1
                v |= UInt64(c & 0x7F) << shift
                if c < 0x80 { break }
                shift += 7
                if shift > 63 { break }
            }
            return v
        }
        while i < b.count {
            let tag = varint()
            var f = ProtoField(number: Int(tag >> 3), wire: Int(tag & 7))
            switch f.wire {
            case 0: f.varint = varint()
            case 1:
                guard i + 8 <= b.count else { return out }
                for k in 0..<8 { f.varint |= UInt64(b[i + k]) << UInt64(8 * k) }
                i += 8
            case 2:
                let n = Int(truncatingIfNeeded: varint())
                guard n >= 0, i + n <= b.count else { return out }
                f.data = Data(b[i..<i + n])
                i += n
            case 5:
                guard i + 4 <= b.count else { return out }
                for k in 0..<4 { f.varint |= UInt64(b[i + k]) << UInt64(8 * k) }
                i += 4
            default: return out
            }
            out.append(f)
        }
        return out
    }

    static func string(_ n: Int, _ s: String) -> ProtoField { ProtoField(number: n, wire: 2, data: Data(s.utf8)) }
    static func int(_ n: Int, _ v: UInt64) -> ProtoField { ProtoField(number: n, wire: 0, varint: v) }
    static func fixed(_ n: Int, _ v: UInt64) -> ProtoField { ProtoField(number: n, wire: 1, varint: v) }
    static func message(_ n: Int, _ f: [ProtoField]) -> ProtoField { ProtoField(number: n, wire: 2, data: f.encoded) }

    /// Repeated fixed64 values, packed or not.
    static func fixedList(_ fields: [ProtoField], _ n: Int) -> [UInt64] {
        var out: [UInt64] = []
        for f in fields where f.number == n {
            if f.wire == 1 { out.append(f.varint); continue }
            let b = [UInt8](f.data)
            for i in stride(from: 0, to: b.count - 7, by: 8) {
                var v: UInt64 = 0
                for k in 0..<8 { v |= UInt64(b[i + k]) << UInt64(8 * k) }
                out.append(v)
            }
        }
        return out
    }
}

extension Array where Element == ProtoField {
    func first(_ n: Int) -> ProtoField? { last { $0.number == n } }
    func sub(_ n: Int) -> [ProtoField] { first(n)?.message ?? [] }

    var encoded: Data {
        var d = Data()
        func put(_ value: UInt64) {
            var v = value
            while v >= 0x80 { d.append(UInt8(v & 0x7F) | 0x80); v >>= 7 }
            d.append(UInt8(v))
        }
        for f in self {
            put(UInt64(f.number) << 3 | UInt64(f.wire))
            switch f.wire {
            case 0: put(f.varint)
            case 1: for k in 0..<8 { d.append(UInt8(truncatingIfNeeded: f.varint >> UInt64(8 * k))) }
            case 5: for k in 0..<4 { d.append(UInt8(truncatingIfNeeded: f.varint >> UInt64(8 * k))) }
            default: put(UInt64(f.data.count)); d.append(f.data)
            }
        }
        return d
    }
}
