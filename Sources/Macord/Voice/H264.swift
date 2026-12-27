import Foundation

/// Cutting H.264 frames into packets and putting them back together.
enum H264 {
    static let start = Data([0, 0, 0, 1])

    /// Where each unit begins and ends, without its start code.
    static func units(_ d: Data) -> [Range<Int>] {
        var out: [Range<Int>] = [], from = -1, i = 0
        let n = d.count
        d.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
            while i + 2 < n {
                if p[i + 2] > 1 { i += 3; continue }
                if p[i] == 0, p[i + 1] == 0, p[i + 2] == 1 {
                    if from >= 0 { out.append(from..<(i > from && p[i - 1] == 0 ? i - 1 : i)) }
                    from = i + 3
                    i += 3
                } else { i += 1 }
            }
        }
        if from >= 0, from < n { out.append(from..<n) }
        return out
    }

    /// Rewrites a frame with long start codes, and says which bytes the server has to be able to read.
    static func readable(_ frame: Data) -> (Data, [Range<Int>]) {
        let frame = Data(frame)
        var out = Data(capacity: frame.count + 16), clear: [Range<Int>] = []
        for u in units(frame) {
            let from = out.count
            out += start
            out += frame[u]
            let type = frame[u.lowerBound] & 31
            let to = type == 1 || type == 5 ? from + 4 + min(u.count, 1 + slice(Data(frame[(u.lowerBound + 1)..<min(u.upperBound, u.lowerBound + 24)]))) : out.count
            if let l = clear.last, l.upperBound == from { clear[clear.count - 1] = l.lowerBound..<to } else { clear.append(from..<to) }
        }
        return (out, clear)
    }

    /// How many bytes the first three numbers of a slice header take. Depacketizers read the third.
    private static func slice(_ d: Data) -> Int {
        var bytes: [UInt8] = [], raw: [Int] = [], zeros = 0
        for (i, b) in d.enumerated() {
            if zeros >= 2, b == 3 { zeros = 0; continue }
            zeros = b == 0 ? zeros + 1 : 0
            bytes.append(b); raw.append(i)
        }
        var bit = 0
        func next() -> Int? { guard bit / 8 < bytes.count else { return nil }; defer { bit += 1 }; return Int(bytes[bit / 8] >> (7 - bit % 8) & 1) }
        for _ in 0..<3 {
            var z = 0
            while let b = next(), b == 0 { z += 1; if z > 31 { return d.count } }
            bit += z
        }
        let last = max(0, (bit - 1) / 8)
        return last < raw.count ? raw[last] + 1 : d.count
    }

    static let limit = 1100

    static func packets(_ frame: Data) -> [Data] {
        var out: [Data] = []
        for u in units(frame) {
            if u.count <= limit { out.append(Data(frame[u])); continue }
            let head = frame[u.lowerBound]
            var i = u.lowerBound + 1
            while i < u.upperBound {
                let j = min(i + limit, u.upperBound)
                out.append(Data([head & 0xE0 | 28, (i == u.lowerBound + 1 ? 0x80 : 0) | (j == u.upperBound ? 0x40 : 0) | head & 31]) + frame[i..<j])
                i = j
            }
        }
        return out
    }
}

/// Collects one person's video packets into frames.
final class VideoReceiver {
    private struct Packet { var time: UInt32; var marker: Bool; var body: Data }
    private var packets: [UInt16: Packet] = [:]
    private var next: UInt16?
    private var highest: UInt16 = 0
    private var asked: [UInt16: (Date, Int)] = [:]
    private var stuck: Date?
    private var hungry = true
    private(set) var wantsKeyframe = false

    func waitForKeyframe() { hungry = true; wantsKeyframe = true }

    /// Whether the decoder can use this frame. After a gap only a keyframe will do.
    func accepts(_ f: Data) -> Bool {
        if hungry {
            guard H264.units(f).contains(where: { f[$0.lowerBound] & 31 == 5 }) else { wantsKeyframe = true; return false }
            hungry = false
        }
        wantsKeyframe = false
        return true
    }

    func add(_ seq: UInt16, _ time: UInt32, _ marker: Bool, _ body: Data) -> [Data] {
        if next == nil { next = seq; highest = seq }
        // Old news.
        if seq &- next! > 0x8000 { return [] }
        packets[seq] = Packet(time: time, marker: marker, body: body)
        asked[seq] = nil
        if seq &- highest < 0x8000 { highest = seq }
        var out: [Data] = []
        while let f = frame() { out.append(f) }
        if packets.isEmpty { stuck = nil } else if stuck == nil { stuck = Date() } else if -stuck!.timeIntervalSinceNow > 0.4 || packets.count > 600 {
            // Given up on what's missing. Start again from the newest frame.
            let from = highest
            packets = packets.filter { $0.key == from && !$0.value.marker }
            next = packets.isEmpty ? from &+ 1 : from
            asked = [:]
            stuck = nil
            waitForKeyframe()
        }
        return out
    }

    /// Packets that should have come by now, each asked for at most a few times.
    func missing() -> [UInt16] {
        guard let next, highest &- next < 0x8000 else { return [] }
        var out: [UInt16] = [], s = next
        let now = Date()
        while s != highest, out.count < 64 {
            if packets[s] == nil {
                let (last, n) = asked[s] ?? (.distantPast, 0)
                if n < 4, now.timeIntervalSince(last) > 0.05 { asked[s] = (now, n + 1); out.append(s) }
            }
            s &+= 1
        }
        return out
    }

    private func frame() -> Data? {
        guard let first = next, let p = packets[first] else { return nil }
        var s = first
        while !packets[s]!.marker {
            s &+= 1
            guard let q = packets[s] else { return nil }
            // A frame that lost its last packet.
            if q.time != p.time { break }
        }
        let complete = packets[s]!.marker && packets[s]!.time == p.time
        let end = complete ? s &+ 1 : s
        var out = Data()
        var i = first
        while i != end {
            let b = packets.removeValue(forKey: i)!.body
            i &+= 1
            guard let h = b.first else { continue }
            switch h & 31 {
            case 24:
                var k = 1
                while k + 2 < b.count { let n = Int(b[k]) << 8 | Int(b[k + 1]); k += 2; guard k + n <= b.count else { break }; out += H264.start; out += b[k..<k + n]; k += n }
            case 28:
                guard b.count > 2 else { continue }
                if b[1] & 0x80 != 0 { out += H264.start; out.append(h & 0xE0 | b[1] & 31) }
                out += b[2...]
            default: out += H264.start; out += b
            }
        }
        next = end
        stuck = nil
        if !complete { waitForKeyframe(); return frame() }
        return out
    }
}
