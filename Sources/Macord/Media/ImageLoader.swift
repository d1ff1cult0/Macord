import AppKit
import CryptoKit
import ImageIO

/// CDN addresses. Pictures are always requested at the size they're shown.
enum CDN {
    /// One size for every avatar, so the same bitmap serves messages, lists and popovers.
    static let avatarPixels = 80

    static func avatar(_ u: User, member: Member? = nil, guild: Snowflake = 0, pixels: Int = avatarPixels) -> String? {
        if let h = member?.avatar, guild != 0 { return "\(Endpoint.cdn)/guilds/\(guild)/users/\(u.id)/avatars/\(h.string).webp?size=\(pixels)" }
        return u.avatar.map { "\(Endpoint.cdn)/avatars/\(u.id)/\($0.string).webp?size=\(pixels)" }
    }
    static func icon(_ g: Guild, pixels: Int = 96) -> String? { g.icon.map { "\(Endpoint.cdn)/icons/\(g.id)/\($0.string).webp?size=\(pixels)" } }
    static func groupIcon(_ c: Channel) -> String? { c.icon.map { "\(Endpoint.cdn)/channel-icons/\(c.id)/\($0.string).webp?size=\(avatarPixels)" } }
    static func emoji(_ id: Snowflake, animated: Bool = false, pixels: Int = 48) -> String { "\(Endpoint.cdn)/emojis/\(id).webp?size=\(pixels)" + (animated ? "&animated=true" : "") }
    static func sticker(_ s: Sticker, pixels: Int = 320) -> String { s.format == 4 ? "\(Endpoint.media)/stickers/\(s.id).gif" : "\(Endpoint.media)/stickers/\(s.id).png?size=\(pixels)" }
    static func banner(_ u: User, _ h: ImageHash) -> String { "\(Endpoint.cdn)/banners/\(u.id)/\(h.string).webp?size=480" }

    /// Asks Discord's proxy to do the downscaling, which saves both the download and the decode.
    static func resized(_ proxy: String, _ w: Int, _ h: Int) -> String {
        guard proxy.contains("/attachments/") || proxy.contains("/external/"), proxy.hasPrefix(Endpoint.media) || proxy.contains("images-ext") || proxy.hasPrefix("http://localhost") else { return proxy }
        return proxy + (proxy.contains("?") ? (proxy.hasSuffix("&") || proxy.hasSuffix("?") ? "" : "&") : "?") + "format=webp&width=\(w)&height=\(h)"
    }
}

/// Downloads, decodes and caches pictures. Decoded bitmaps live in an LRU with a fixed byte budget;
/// everything else stays on disk.
final class ImageLoader {
    static let shared = ImageLoader()

    private struct Entry { var image: CGImage; var cost: Int; var used: UInt64 }
    private var cache: [String: Entry] = [:]
    private var total = 0
    private var clock: UInt64 = 0
    private var waiting: [String: [(owner: () -> Bool, then: (CGImage) -> Void)]] = [:]
    private var failed: [String: Date] = [:]
    private let work = DispatchQueue(label: "images", qos: .utility)
    /// Bitmaps on screen are owned by their layers; this budget is only for what might come back.
    var budget = 12 << 20

    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil
        c.httpMaximumConnectionsPerHost = 6
        c.httpAdditionalHeaders = ["User-Agent": Client.userAgent]
        let q = OperationQueue()
        q.underlyingQueue = work
        return URLSession(configuration: c, delegate: nil, delegateQueue: q)
    }()

    static let folder: URL = {
        let u = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent(Endpoint.mock == nil ? "Macord" : "Macord-mock", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()

    func cached(_ url: String) -> CGImage? {
        guard var e = cache[url] else { return nil }
        clock += 1
        e.used = clock
        cache[url] = e
        return e.image
    }

    /// `alive` is checked before decoding, so scrolling quickly past pictures costs nothing.
    func load(_ url: String, pixels: Int, alive: @escaping () -> Bool = { true }, _ then: @escaping (CGImage) -> Void) {
        if let i = cached(url) { then(i); return }
        if let f = failed[url], f > Date() { return }
        if waiting[url] != nil { waiting[url]!.append((alive, then)); return }
        waiting[url] = [(alive, then)]
        data(url) { [weak self] data in
            guard let self else { return }
            let wanted = DispatchQueue.main.sync { () -> Bool in
                if self.waiting[url]?.contains(where: { $0.owner() }) ?? false { return true }
                self.waiting[url] = nil
                return false
            }
            guard wanted else { return }
            let image = data.flatMap { ImageLoader.decode($0, pixels) } ?? Twemoji.fallback(url, pixels)
            DispatchQueue.main.async {
                let list = self.waiting.removeValue(forKey: url) ?? []
                guard let image else { self.failed[url] = Date().addingTimeInterval(120); return }
                self.store(url, image)
                for w in list where w.owner() { w.then(image) }
            }
        }
    }

    /// Raw bytes from disk or the network. Calls back on the image queue.
    func data(_ url: String, _ then: @escaping (Data?) -> Void) {
        let file = ImageLoader.file(for: url)
        work.async { [self] in
            if let d = try? Data(contentsOf: file, options: .mappedIfSafe) { autoreleasepool { then(d) }; return }
            guard let u = URL(string: url) else { then(nil); return }
            session.dataTask(with: u) { data, response, _ in
                guard let data, (200..<300).contains((response as? HTTPURLResponse)?.statusCode ?? 0) else { then(nil); return }
                try? data.write(to: file)
                autoreleasepool { then(data) }
            }.resume()
        }
    }

    private static func decode(_ d: Data, _ pixels: Int) -> CGImage? {
        guard let s = CGImageSourceCreateWithData(d as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(s, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: pixels,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    }

    private func store(_ url: String, _ image: CGImage) {
        clock += 1
        let cost = image.bytesPerRow * image.height
        if let old = cache[url] { total -= old.cost }
        cache[url] = Entry(image: image, cost: cost, used: clock)
        total += cost
        if total > budget { evict(to: budget * 3 / 4) }
    }

    private func evict(to target: Int) {
        for (k, e) in cache.sorted(by: { $0.value.used < $1.value.used }) {
            if total <= target { break }
            cache[k] = nil
            total -= e.cost
        }
    }

    func purge() { cache = [:]; total = 0; failed = [:] }

    /// Signed URLs change every day, so the cache key ignores the signature but keeps the size.
    private static func file(for url: String) -> URL {
        var key = url
        if let q = url.firstIndex(of: "?") {
            let keep = url[url.index(after: q)...].split(separator: "&").filter { !$0.hasPrefix("ex=") && !$0.hasPrefix("is=") && !$0.hasPrefix("hm=") }
            key = url[..<q] + "?" + keep.joined(separator: "&")
        }
        let h = Insecure.MD5.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent(h)
    }

    /// Keeps the disk cache under 200 MB by dropping the oldest files.
    func trimDisk() {
        work.async {
            let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
            guard let files = try? FileManager.default.contentsOfDirectory(at: ImageLoader.folder, includingPropertiesForKeys: Array(keys)) else { return }
            var list = files.compactMap { f -> (URL, Int, Date)? in
                guard let v = try? f.resourceValues(forKeys: keys) else { return nil }
                return (f, v.fileSize ?? 0, v.contentModificationDate ?? .distantPast)
            }
            var size = list.reduce(0) { $0 + $1.1 }
            guard size > 200 << 20 else { return }
            list.sort { $0.2 < $1.2 }
            for f in list where size > 150 << 20 { try? FileManager.default.removeItem(at: f.0); size -= f.1 }
        }
    }

    func clearDisk() { work.async { try? FileManager.default.removeItem(at: ImageLoader.folder); try? FileManager.default.createDirectory(at: ImageLoader.folder, withIntermediateDirectories: true) } }
}

/// A layer that shows a remote picture. Animated ones only decode the frame on screen, and only move
/// while the window is active.
final class ImageLayer: CALayer {
    private(set) var url: String?
    private var animator: Animator?

    override init() {
        super.init()
        contentsGravity = .resizeAspectFill
        masksToBounds = true
        cornerCurve = .continuous
        actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull(), "backgroundColor": NSNull(), "cornerRadius": NSNull(), "frame": NSNull(), "opacity": NSNull()]
    }
    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ url: String?, pixels: Int, animated: Bool = false) {
        guard url != self.url else { return }
        self.url = url
        animator = nil
        contents = nil
        guard let url else { return }
        if animated {
            ImageLoader.shared.data(url) { [weak self] d in
                guard let d, let a = Animator(d, pixels: pixels) else { return }
                DispatchQueue.main.async {
                    guard let self, self.url == url else { return }
                    self.animator = a
                    a.start { [weak self] in self?.contents = $0 }
                }
            }
            return
        }
        ImageLoader.shared.load(url, pixels: pixels, alive: { [weak self] in self?.url == url }) { [weak self] i in
            guard let self, self.url == url else { return }
            self.contents = i
        }
    }

    func clear() { url = nil; animator = nil; contents = nil }
}

/// Plays an animated GIF, WebP or APNG one frame at a time.
final class Animator {
    private let source: CGImageSource
    private let count: Int
    private let pixels: Int
    private var index = 0
    private var apply: ((CGImage) -> Void)?
    private static let queue = DispatchQueue(label: "animation", qos: .utility)
    static var enabled: Bool { UserDefaults.standard.object(forKey: "animate") as? Bool ?? true }

    init?(_ d: Data, pixels: Int) {
        guard let s = CGImageSourceCreateWithData(d as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        source = s
        count = CGImageSourceGetCount(s)
        self.pixels = pixels
        if count == 0 { return nil }
    }

    func start(_ apply: @escaping (CGImage) -> Void) { self.apply = apply; step() }

    private func step() {
        // Paused in the background: hold the current frame and look again in a while.
        if index > 0, !NSApp.isActive || !Animator.enabled {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.step() }
            return
        }
        let i = index % count
        Animator.queue.async { [weak self] in
            guard let self else { return }
            let frame = autoreleasepool {
                CGImageSourceCreateThumbnailAtIndex(self.source, i, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: self.pixels, kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
            }
            let delay = self.delay(i)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if let frame { self.apply?(frame) }
                guard self.count > 1 else { return }
                self.index += 1
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.step() }
            }
        }
    }

    private func delay(_ i: Int) -> Double {
        guard let p = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any] else { return 0.1 }
        for (dict, key, raw) in [(kCGImagePropertyGIFDictionary, kCGImagePropertyGIFDelayTime, kCGImagePropertyGIFUnclampedDelayTime),
                                 (kCGImagePropertyWebPDictionary, kCGImagePropertyWebPDelayTime, kCGImagePropertyWebPUnclampedDelayTime),
                                 (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGDelayTime, kCGImagePropertyAPNGUnclampedDelayTime)] {
            if let d = p[dict] as? [CFString: Any], let v = (d[raw] ?? d[key]) as? Double, v > 0 { return max(0.03, v) }
        }
        return 0.1
    }
}
