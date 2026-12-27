import AppKit

/// Flat, solid panels with thin lines between them, in the system's fonts and accent colour.
enum Theme {
    static var fontSize: CGFloat = {
        let s = UserDefaults.standard.double(forKey: "fontSize")
        return s == 0 ? 14 : s
    }()

    static func font(_ delta: CGFloat = 0, _ weight: NSFont.Weight = .regular) -> NSFont { .systemFont(ofSize: fontSize + delta, weight: weight) }
    static func mono(_ delta: CGFloat = -1) -> NSFont { .monospacedSystemFont(ofSize: fontSize + delta, weight: .regular) }

    private static func pair(_ light: UInt32, _ dark: UInt32) -> NSColor {
        let l = color(light)!, d = color(dark)!
        return NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? d : l }
    }
    /// Servers, channels and the title strip.
    static let base = pair(0xECEDF0, 0x121215)
    /// The conversation and the member list.
    static let chat = pair(0xFBFBFC, 0x1A1A1E)
    /// Cards, the message field and anything that floats.
    static let raised = pair(0xFFFFFF, 0x232328)
    static let field = pair(0xF1F2F4, 0x121215)
    static let line = NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .white.withAlphaComponent(0.08) : .black.withAlphaComponent(0.1) }

    static let text = NSColor.labelColor
    static let secondary = NSColor.secondaryLabelColor
    static let tertiary = NSColor.tertiaryLabelColor
    static let fill = NSColor.quaternarySystemFill
    static let strongFill = NSColor.tertiarySystemFill
    static let hover = NSColor.quinarySystemFill
    static let mention = NSColor.systemOrange
    static let danger = NSColor.systemRed

    static let placeholders: [NSColor] = [.systemBlue, .systemGray, .systemGreen, .systemOrange, .systemRed, .systemPink]

    static func color(_ rgb: UInt32) -> NSColor? {
        rgb == 0 ? nil : NSColor(srgbRed: CGFloat(rgb >> 16 & 255) / 255, green: CGFloat(rgb >> 8 & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    /// Role colours are picked for one background only; nudge the unreadable ones towards legible.
    static func readable(_ rgb: UInt32, dark: Bool) -> NSColor? {
        guard let c = color(rgb) else { return nil }
        let l = 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent
        if dark, l < 0.28 { return c.blended(withFraction: (0.28 - l) * 1.6 + 0.15, of: .white) }
        if !dark, l > 0.62 { return c.blended(withFraction: (l - 0.62) * 1.1 + 0.2, of: .black) }
        return c
    }

    static func statusColor(_ s: Status) -> NSColor {
        switch s {
        case .online: .systemGreen
        case .idle: .systemYellow
        case .dnd: .systemRed
        case .streaming: .systemPurple
        case .offline, .invisible: .systemGray
        }
    }

    private static let sameDay: DateFormatter = { let f = DateFormatter(); f.timeStyle = .short; f.dateStyle = .none; return f }()
    private static let otherDay: DateFormatter = { let f = DateFormatter(); f.timeStyle = .short; f.dateStyle = .short; f.doesRelativeDateFormatting = true; return f }()
    private static let dayOnly: DateFormatter = { let f = DateFormatter(); f.dateStyle = .long; f.timeStyle = .none; f.doesRelativeDateFormatting = true; return f }()
    private static let full: DateFormatter = { let f = DateFormatter(); f.dateStyle = .full; f.timeStyle = .short; return f }()
    private static let relative: RelativeDateTimeFormatter = { let f = RelativeDateTimeFormatter(); f.dateTimeStyle = .numeric; return f }()

    static func time(_ d: Date) -> String { sameDay.string(from: d) }
    static func stamp(_ d: Date) -> String { otherDay.string(from: d) }
    static func day(_ d: Date) -> String { dayOnly.string(from: d) }
    static func fullDate(_ d: Date) -> String { full.string(from: d) }
    static func ago(_ d: Date) -> String { abs(d.timeIntervalSinceNow) < 60 ? "just now" : relative.localizedString(for: d, relativeTo: Date()) }
    static func duration(_ s: Double) -> String {
        let t = Int(s.rounded())
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }
    static func short(_ n: Int) -> String { n < 10_000 ? String(n) : n < 1_000_000 ? "\(n / 1000)K" : String(format: "%.1fM", Double(n) / 1_000_000) }

    static func symbol(_ name: String, _ size: CGFloat = 13, _ weight: NSFont.Weight = .medium, _ color: NSColor? = nil) -> NSImage {
        var c = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
        if let color { c = c.applying(.init(paletteColors: [color])) }
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(c) ?? NSImage()
    }

    static func draw(symbol name: String, in r: CGRect, size: CGFloat = 13, weight: NSFont.Weight = .medium, color: NSColor) {
        let i = symbol(name, size, weight, color)
        i.draw(in: CGRect(x: r.midX - i.size.width / 2, y: r.midY - i.size.height / 2, width: i.size.width, height: i.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}

extension NSAttributedString.Key {
    static let action = NSAttributedString.Key("macord.action")
    static let pill = NSAttributedString.Key("macord.pill")         // NSColor behind the text
    static let spoiler = NSAttributedString.Key("macord.spoiler")   // Int
    static let emoji = NSAttributedString.Key("macord.emoji")       // EmojiBox
    static let markup = NSAttributedString.Key("macord.markup")     // String sent instead of what's shown
}

extension String {
    func size(_ f: NSFont) -> CGSize { Twemoji.isIn(self) ? Twemoji.attributed(self, [.font: f]).size() : (self as NSString).size(withAttributes: [.font: f]) }

    func draw(in r: CGRect, _ f: NSFont, _ c: NSColor, align: NSTextAlignment = .left, truncate: NSLineBreakMode = .byTruncatingTail) {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = truncate
        p.alignment = align
        if Twemoji.isIn(self) { Twemoji.attributed(self, [.font: f, .foregroundColor: c, .paragraphStyle: p]).draw(with: r, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine]); return }
        (self as NSString).draw(with: r, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: [.font: f, .foregroundColor: c, .paragraphStyle: p])
    }
}

extension NSView {
    var isDark: Bool { effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }

    func pin(_ v: NSView, _ i: NSEdgeInsets = NSEdgeInsets()) {
        v.translatesAutoresizingMaskIntoConstraints = false
        addSubview(v)
        NSLayoutConstraint.activate([
            v.topAnchor.constraint(equalTo: topAnchor, constant: i.top), v.leadingAnchor.constraint(equalTo: leadingAnchor, constant: i.left),
            trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: i.right), bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: i.bottom),
        ])
    }
}

/// A closure-based button, for the many small icon buttons.
final class IconButton: NSButton {
    private var handler: () -> Void
    private var disc = false
    init(_ symbol: String, _ tip: String, size: CGFloat = 15, bordered: Bool = false, _ handler: @escaping () -> Void) {
        self.handler = handler
        super.init(frame: .zero)
        image = Theme.symbol(symbol, size)
        toolTip = tip
        setAccessibilityLabel(tip)
        isBordered = false
        disc = bordered
        imagePosition = .imageOnly
        contentTintColor = Theme.secondary
        target = self
        action = #selector(fire)
        refusesFirstResponder = true
    }
    required init?(coder: NSCoder) { fatalError() }
    func set(_ symbol: String, _ tip: String, tint: NSColor = Theme.secondary, size: CGFloat = 15) {
        image = Theme.symbol(symbol, size)
        toolTip = tip
        setAccessibilityLabel(tip)
        contentTintColor = tint
    }
    @objc private func fire() { handler() }

    /// The round buttons of a call.
    override var intrinsicContentSize: NSSize { disc ? NSSize(width: 44, height: 44) : super.intrinsicContentSize }
    override var alignmentRectInsets: NSEdgeInsets { disc ? NSEdgeInsets() : super.alignmentRectInsets }
    override func draw(_ d: NSRect) {
        if disc {
            let circle = NSBezierPath(ovalIn: bounds)
            (bezelColor ?? Theme.strongFill).setFill()
            circle.fill()
            if isHighlighted { Theme.strongFill.setFill(); circle.fill() }
        }
        super.draw(d)
    }
}

final class TextButton: FlatButton {
    init(_ title: String, prominent: Bool = false, destructive: Bool = false, _ handler: @escaping () -> Void) {
        super.init(title, look: .filled, handler)
        controlSize = .large
        if prominent { bezelColor = .controlAccentColor; keyEquivalent = "\r" }
        if destructive { hasDestructiveAction = true; contentTintColor = Theme.danger }
    }
    required init?(coder: NSCoder) { fatalError() }
}

/// Menu items that take closures.
final class MenuItem: NSMenuItem {
    private var handler: (() -> Void)?
    convenience init(_ title: String, _ symbol: String? = nil, on: Bool = false, danger: Bool = false, _ handler: (() -> Void)? = nil) {
        self.init(title: title, action: nil, keyEquivalent: "")
        self.handler = handler
        if handler != nil { target = self; action = #selector(fire) }
        if let symbol { image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        state = on ? .on : .off
        if danger { attributedTitle = NSAttributedString(string: title, attributes: [.foregroundColor: Theme.danger, .font: NSFont.menuFont(ofSize: 0)]) }
    }
    convenience init(_ title: String, _ symbol: String? = nil, submenu: [NSMenuItem]) {
        self.init(title, symbol)
        let m = NSMenu()
        m.items = submenu
        self.submenu = m
    }
    @objc private func fire() { handler?() }
}

extension NSMenu {
    static func of(_ items: [NSMenuItem?]) -> NSMenu {
        let m = NSMenu()
        for i in items.compactMap({ $0 }) {
            if i.isSeparatorItem, m.items.last?.isSeparatorItem ?? true { continue }
            m.addItem(i)
        }
        if m.items.last?.isSeparatorItem ?? false { m.removeItem(at: m.items.count - 1) }
        return m
    }
}

enum Alert {
    static func show(_ title: String, _ text: String, in window: NSWindow? = NSApp.keyWindow ?? NSApp.mainWindow) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        if let window { a.beginSheetModal(for: window) } else { a.runModal() }
    }

    static func confirm(_ title: String, _ text: String, _ button: String, destructive: Bool = true, _ then: @escaping () -> Void) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.addButton(withTitle: button).hasDestructiveAction = destructive
        a.addButton(withTitle: "Cancel")
        let done: (NSApplication.ModalResponse) -> Void = { if $0 == .alertFirstButtonReturn { then() } }
        if let w = NSApp.keyWindow ?? NSApp.mainWindow { a.beginSheetModal(for: w, completionHandler: done) } else { done(a.runModal()) }
    }

    static func ask(_ title: String, _ text: String = "", placeholder: String = "", value: String = "", button: String = "OK", _ then: @escaping (String) -> Void) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        let f = NSTextField(frame: CGRect(x: 0, y: 0, width: 260, height: 24))
        f.placeholderString = placeholder
        f.stringValue = value
        a.accessoryView = f
        a.window.initialFirstResponder = f
        a.addButton(withTitle: button)
        a.addButton(withTitle: "Cancel")
        let done: (NSApplication.ModalResponse) -> Void = { if $0 == .alertFirstButtonReturn { then(f.stringValue) } }
        if let w = NSApp.keyWindow ?? NSApp.mainWindow { a.beginSheetModal(for: w, completionHandler: done) } else { done(a.runModal()) }
    }
}
