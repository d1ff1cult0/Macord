import AppKit

/// Laid-out text: Core Text lines with positions, ready to draw, hit-test and select.
final class TextBlock {
    struct Line { var line: CTLine; var x: CGFloat; var baseline: CGFloat; var top: CGFloat; var bottom: CGFloat; var range: NSRange }
    let string: NSAttributedString
    private(set) var lines: [Line] = []
    private(set) var size: CGSize = .zero
    private(set) var emoji: [(box: EmojiBox, rect: CGRect)] = []

    init(_ s: NSAttributedString, width: CGFloat, maxLines: Int = 0) {
        string = s
        guard s.length > 0, width > 1 else { return }
        let setter = CTFramesetterCreateWithAttributedString(s)
        let tall: CGFloat = 100_000
        let frame = CTFramesetterCreateFrame(setter, CFRange(), CGPath(rect: CGRect(x: 0, y: 0, width: width, height: tall), transform: nil), nil)
        let ct = CTFrameGetLines(frame) as! [CTLine]
        var origins = [CGPoint](repeating: .zero, count: ct.count)
        CTFrameGetLineOrigins(frame, CFRange(), &origins)
        let shift = 0.0
        lines.reserveCapacity(ct.count)
        for (i, original) in ct.enumerated() {
            if maxLines > 0, i == maxLines { break }
            var l = original
            let r = CTLineGetStringRange(l)
            var range = NSRange(location: r.location, length: r.length)
            if maxLines > 0, i == maxLines - 1, ct.count > maxLines {
                // Join the rest and let Core Text put the ellipsis in.
                let tail = NSMutableAttributedString(attributedString: s.attributedSubstring(from: NSRange(location: r.location, length: s.length - r.location)))
                tail.mutableString.replaceOccurrences(of: "\n", with: " ", range: NSRange(location: 0, length: tail.length))
                let dots = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: s.attributes(at: r.location, effectiveRange: nil).filter { $0.key == .font || $0.key == .foregroundColor }))
                l = CTLineCreateTruncatedLine(CTLineCreateWithAttributedString(tail), Double(width), .end, dots) ?? l
                range.length = s.length - r.location
            }
            var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
            let w = CTLineGetTypographicBounds(l, &ascent, &descent, &leading)
            let baseline = tall - origins[i].y + shift
            lines.append(Line(line: l, x: origins[i].x, baseline: baseline, top: baseline - ascent, bottom: baseline + descent + leading, range: range))
            size.width = max(size.width, origins[i].x + w - CTLineGetTrailingWhitespaceWidth(l))
            size.height = max(size.height, baseline + descent + leading)
        }
        size = CGSize(width: ceil(min(size.width, width)), height: ceil(size.height))
        eachRun { attrs, rect, _ in if attrs[.spoiler] == nil, let e = attrs[.emoji] as? EmojiBox { self.emoji.append((e, rect)) } }
    }

    private func eachRun(_ body: ([NSAttributedString.Key: Any], CGRect, Line) -> Void) {
        for l in lines {
            for run in CTLineGetGlyphRuns(l.line) as! [CTRun] {
                let a = CTRunGetAttributes(run) as! [NSAttributedString.Key: Any]
                var ascent: CGFloat = 0, descent: CGFloat = 0
                let w = CTRunGetTypographicBounds(run, CFRange(), &ascent, &descent, nil)
                let r = CTRunGetStringRange(run)
                let x = CTLineGetOffsetForStringIndex(l.line, r.location, nil)
                body(a, CGRect(x: l.x + x, y: l.baseline - ascent, width: w, height: ascent + descent), l)
            }
        }
    }

    func draw(at o: CGPoint, in c: CGContext, selection: NSRange? = nil) {
        // Merge neighbouring runs so a pill has no seams.
        var pills: [(CGRect, NSColor)] = []
        eachRun { a, r, _ in
            let color = a[.spoiler] != nil ? NSColor.systemGray : a[.pill] as? NSColor
            guard let color else { return }
            let box = r.insetBy(dx: 0, dy: -1).offsetBy(dx: o.x, dy: o.y)
            if let last = pills.last, last.1 === color || last.1 == color, abs(last.0.maxX - box.minX) < 0.5, abs(last.0.midY - box.midY) < 4 { pills[pills.count - 1].0 = last.0.union(box) } else { pills.append((box, color)) }
        }
        for (r, color) in pills { color.setFill(); NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4).fill() }
        if let selection, selection.length > 0 {
            NSColor.selectedTextBackgroundColor.setFill()
            for r in rects(selection) { r.offsetBy(dx: o.x, dy: o.y).fill() }
        }
        c.saveGState()
        c.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        for l in lines {
            c.textPosition = CGPoint(x: o.x + l.x, y: o.y + l.baseline)
            var hidden = false
            for run in CTLineGetGlyphRuns(l.line) as! [CTRun] where (CTRunGetAttributes(run) as! [NSAttributedString.Key: Any])[.spoiler] != nil { hidden = true }
            if !hidden { CTLineDraw(l.line, c) } else {
                // Spoiler text is never drawn, only its cover.
                for run in CTLineGetGlyphRuns(l.line) as! [CTRun] where (CTRunGetAttributes(run) as! [NSAttributedString.Key: Any])[.spoiler] == nil {
                    c.textPosition = CGPoint(x: o.x + l.x, y: o.y + l.baseline)
                    CTRunDraw(run, c, CFRange())
                }
            }
            // Core Text ignores strikethrough.
            for run in CTLineGetGlyphRuns(l.line) as! [CTRun] {
                let a = CTRunGetAttributes(run) as! [NSAttributedString.Key: Any]
                guard a[.strikethroughStyle] != nil, a[.spoiler] == nil, let f = a[.font] as? NSFont else { continue }
                let x = CTLineGetOffsetForStringIndex(l.line, CTRunGetStringRange(run).location, nil)
                (a[.foregroundColor] as? NSColor ?? Theme.text).setFill()
                CGRect(x: o.x + l.x + x, y: o.y + l.baseline - f.xHeight / 2 - 0.5, width: CTRunGetTypographicBounds(run, CFRange(), nil, nil, nil), height: 1).fill()
            }
        }
        c.restoreGState()
    }

    func rects(_ range: NSRange) -> [CGRect] {
        lines.compactMap { l in
            let r = NSIntersectionRange(l.range, range)
            guard r.length > 0 else { return nil }
            let a = CTLineGetOffsetForStringIndex(l.line, r.location, nil), b = CTLineGetOffsetForStringIndex(l.line, NSMaxRange(r), nil)
            return CGRect(x: l.x + min(a, b), y: l.top, width: abs(b - a), height: l.bottom - l.top)
        }
    }

    /// The character boundary nearest to a point.
    func index(at p: CGPoint) -> Int {
        guard let first = lines.first else { return 0 }
        if p.y < first.top { return 0 }
        guard let l = lines.first(where: { p.y < $0.bottom }) else { return string.length }
        let i = CTLineGetStringIndexForPosition(l.line, CGPoint(x: p.x - l.x, y: 0))
        return i == kCFNotFound ? l.range.location : i
    }

    func action(at p: CGPoint) -> (TextAction, NSRange)? {
        for l in lines where p.y >= l.top && p.y < l.bottom {
            for run in CTLineGetGlyphRuns(l.line) as! [CTRun] {
                let a = CTRunGetAttributes(run) as! [NSAttributedString.Key: Any]
                guard let action = a[.action] as? TextAction else { continue }
                let r = CTRunGetStringRange(run)
                let x = l.x + CTLineGetOffsetForStringIndex(l.line, r.location, nil)
                if p.x >= x, p.x <= x + CTRunGetTypographicBounds(run, CFRange(), nil, nil, nil) { return (action, NSRange(location: r.location, length: r.length)) }
            }
        }
        return nil
    }

    func text(_ range: NSRange) -> String {
        let r = NSIntersectionRange(range, NSRange(location: 0, length: string.length))
        guard r.length > 0 else { return "" }
        var out = ""
        string.enumerateAttribute(.markup, in: r) { v, part, _ in out += v as? String ?? (string.string as NSString).substring(with: part) }
        return out
    }
}
