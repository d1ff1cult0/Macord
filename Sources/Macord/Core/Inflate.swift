import Foundation
import zlib

/// One shared inflate context for the gateway's `zlib-stream` transport compression.
/// Output goes into an mmap'd buffer, so a huge READY payload never leaves holes in the heap.
final class InflateStream {
    private var stream = z_stream()

    init() { inflateInit_(&stream, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) }
    deinit { inflateEnd(&stream) }

    /// Inflates one complete gateway message.
    func message(_ data: Data) -> JSONDocument? {
        var capacity = Swift.max(64 << 10, data.count * 6)
        guard var out = InflateStream.map(capacity) else { return nil }
        var used = 0
        var failed = false

        data.withUnsafeBytes { (input: UnsafeRawBufferPointer) in
            stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: UInt8.self).baseAddress)
            stream.avail_in = uInt(input.count)
            while true {
                if used == capacity {
                    guard let bigger = InflateStream.map(capacity * 2) else { failed = true; return }
                    memcpy(bigger.baseAddress!, out.baseAddress!, used)
                    munmap(out.baseAddress!, out.count)
                    out = bigger
                    capacity *= 2
                }
                stream.next_out = out.baseAddress!.advanced(by: used).assumingMemoryBound(to: UInt8.self)
                stream.avail_out = uInt(capacity - used)
                let status = inflate(&stream, Z_SYNC_FLUSH)
                used = capacity - Int(stream.avail_out)
                if status != Z_OK && status != Z_BUF_ERROR && status != Z_STREAM_END { failed = true; return }
                if stream.avail_in == 0 && stream.avail_out > 0 { return }
                if status == Z_BUF_ERROR && stream.avail_out > 0 { return }
            }
        }
        if failed { munmap(out.baseAddress!, out.count); return nil }
        return JSONDocument(adopting: out, count: used)
    }

    private static func map(_ size: Int) -> UnsafeMutableRawBufferPointer? {
        guard let p = mmap(nil, size, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0), p != MAP_FAILED else { return nil }
        return UnsafeMutableRawBufferPointer(start: p, count: size)
    }
}
