import AppKit

/// The emoji drawings Discord uses: Twemoji, by Twitter and its contributors (CC-BY 4.0).
/// Each picture is fetched once, when first shown. Without a connection, Apple's glyph stands in.
enum Twemoji {
    static let base = "https://cdn.jsdelivr.net/gh/jdecked/twemoji@15.1.0/assets/72x72/"
    static var enabled = UserDefaults.standard.object(forKey: "twemoji") as? Bool ?? true
    /// The layer being drawn, when it isn't a view's own.
    static weak var target: CALayer?

    static func url(_ s: String) -> String {
        let all = s.unicodeScalars
        let plain = all.contains { $0.value == 0x200D } ? Array(all) : all.filter { $0.value != 0xFE0F }
        return base + plain.map { String($0.value, radix: 16) }.joined(separator: "-") + ".png"
    }

    /// Apple's version, for when the picture can't be had.
    static func fallback(_ url: String, _ pixels: Int) -> CGImage? {
        guard url.hasPrefix(base) else { return nil }
        var s = ""
        for p in url.dropFirst(base.count).dropLast(4).split(separator: "-") { if let v = UInt32(p, radix: 16), let u = Unicode.Scalar(v) { s.unicodeScalars.append(u) } }
        if s.unicodeScalars.count == 1 { s.unicodeScalars.append("\u{FE0F}") }
        let n = CGFloat(pixels)
        guard let c = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        let l = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: n * 0.8)]))
        let b = CTLineGetBoundsWithOptions(l, [])
        c.textPosition = CGPoint(x: (n - b.width) / 2, y: (n - b.height) / 2 - b.minY)
        CTLineDraw(l, c)
        return c.makeImage()
    }

    /// Quick enough to ask for every string that's drawn.
    static func isIn(_ s: String) -> Bool { enabled && s.utf8.contains { $0 >= 0xE2 } && s.contains(where: \.isEmoji) }

    /// Text for AppKit to draw, with the emoji as pictures. Redraws the view when one arrives late.
    static func attributed(_ s: String, _ a: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let size = ((a[.font] as? NSFont)?.pointSize ?? 13) * 1.2
        var plain = ""
        func flush() { if !plain.isEmpty { out.append(NSAttributedString(string: plain, attributes: a)); plain = "" } }
        for c in s {
            guard c.isEmoji else { plain.append(c); continue }
            flush()
            let u = url(String(c)), t = NSTextAttachment()
            t.bounds = CGRect(x: 0, y: -size * 0.19, width: size, height: size)
            if let i = ImageLoader.shared.cached(u) { t.image = NSImage(cgImage: i, size: t.bounds.size) } else {
                t.image = blank
                let view = NSView.focusView, layer = target
                if view != nil || layer != nil { ImageLoader.shared.load(u, pixels: 48) { [weak view, weak layer] _ in view?.needsDisplay = true; layer?.setNeedsDisplay() } }
            }
            let x = NSMutableAttributedString(attachment: t)
            x.addAttributes(a, range: NSRange(location: 0, length: x.length))
            out.append(x)
        }
        flush()
        return out
    }
    private static let blank = NSImage(size: CGSize(width: 1, height: 1))
}

extension Emoji {
    /// Where its picture is, or nil if it should be drawn as text.
    func picture(pixels: Int = 48) -> String? { id != 0 ? CDN.emoji(id, animated: animated, pixels: pixels) : Twemoji.enabled ? Twemoji.url(name) : nil }
}
