import AppKit
import AVKit

/// Pictures and videos, full size over the window.
final class MediaViewer: NSView {
    struct Item { var url: String; var preview: String; var name: String; var width: Int; var height: Int }
    private static weak var current: MediaViewer?

    private let items: [Item]
    private var index: Int
    private let picture = CALayer()
    private var animator: Animator?
    private var player: AVPlayerView?
    private var zoomed = false
    private var token = 0

    static func show(_ items: [Item], at i: Int, in w: NSWindow?) {
        guard !items.isEmpty else { return }
        MediaViewer(items, min(i, items.count - 1)).present(in: w)
    }

    static func play(_ url: String, _ size: CGSize, in w: NSWindow?) {
        // macOS has no WebM decoder; a browser does.
        if (URL(string: url)?.pathExtension.lowercased()) == "webm", let u = URL(string: url) { NSWorkspace.shared.open(u); return }
        let v = MediaViewer([Item(url: url, preview: url, name: URL(string: url)?.lastPathComponent ?? "video.mp4", width: Int(size.width), height: Int(size.height))], 0)
        guard let u = URL(string: url) else { return }
        let p = AVPlayerView()
        p.player = AVPlayer(url: u)
        p.controlsStyle = .floating
        p.showsFullScreenToggleButton = true
        v.addSubview(p)
        v.player = p
        v.present(in: w)
        p.player?.play()
    }

    static func copy(_ url: String) {
        ImageLoader.shared.data(url) { d in
            guard let d, let i = NSImage(data: d) else { Alert.show("Couldn't copy the image", "It didn't load."); return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([i])
        }
    }

    private init(_ i: [Item], _ n: Int) {
        items = i
        index = n
        super.init(frame: .zero)
        wantsLayer = true
        layer!.backgroundColor = NSColor.black.withAlphaComponent(0.82).cgColor
        picture.contentsGravity = .resizeAspect
        layer!.addSublayer(picture)
    }
    required init?(coder: NSCoder) { fatalError() }

    private func present(in w: NSWindow?) {
        guard let host = w?.contentView else { return }
        MediaViewer.current?.close()
        MediaViewer.current = self
        frame = host.bounds
        autoresizingMask = [.width, .height]
        host.addSubview(self)
        let bar = NSStackView()
        bar.spacing = 6
        func add(_ s: String, _ t: String, _ f: @escaping () -> Void) { let b = IconButton(s, t, size: 15, f); b.contentTintColor = .white; b.widthAnchor.constraint(equalToConstant: 34).isActive = true; b.heightAnchor.constraint(equalToConstant: 34).isActive = true; bar.addArrangedSubview(b) }
        add("safari", "Open in browser") { [weak self] in if let u = self.flatMap({ URL(string: $0.items[$0.index].url) }) { NSWorkspace.shared.open(u) } }
        if player == nil { add("doc.on.doc", "Copy") { [weak self] in if let self { MediaViewer.copy(self.items[self.index].url) } } }
        add("square.and.arrow.down", "Save") { [weak self] in if let self { Actions.save(self.items[self.index].url, as: self.items[self.index].name) } }
        add("xmark", "Close") { [weak self] in self?.close() }
        bar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bar)
        NSLayoutConstraint.activate([bar.topAnchor.constraint(equalTo: topAnchor, constant: 14), bar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16)])
        w?.makeFirstResponder(self)
        if player == nil { load() }
        alphaValue = 0
        animator().alphaValue = 1
    }

    private func load() {
        token += 1
        let t = token, i = items[index]
        zoomed = false
        animator = nil
        picture.contents = nil
        let scale = window?.backingScaleFactor ?? 2
        let limit = Int(max(bounds.width, bounds.height) * scale)
        ImageLoader.shared.data(i.url) { [weak self] d in
            guard let self, self.token == t, let d else { return }
            if let a = Animator(d, pixels: min(limit, 1400)) { self.animator = a; a.start { [weak self] f in self?.picture.contents = f }; return }
            DispatchQueue.global(qos: .userInitiated).async {
                let o = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: limit, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary
                let image = CGImageSourceCreateWithData(d as CFData, nil).flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, o) }
                DispatchQueue.main.async { if self.token == t { self.picture.contents = image } }
            }
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let area = bounds.insetBy(dx: 40, dy: 56)
        let i = items[index]
        var f = area
        if i.width > 0, i.height > 0 {
            let k = min(area.width / CGFloat(i.width), area.height / CGFloat(i.height), zoomed || player != nil ? 4 : 1)
            f = CGRect(x: area.midX - CGFloat(i.width) * k / 2, y: area.midY - CGFloat(i.height) * k / 2, width: CGFloat(i.width) * k, height: CGFloat(i.height) * k)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.frame = f
        CATransaction.commit()
        player?.frame = f
    }

    override var acceptsFirstResponder: Bool { true }
    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        if picture.frame.contains(p), player == nil { zoomed.toggle(); needsLayout = true } else { close() }
    }
    override func scrollWheel(with e: NSEvent) {}
    override func keyDown(with e: NSEvent) {
        switch e.keyCode {
        case 53, 49: close()
        case 123 where items.count > 1: index = (index - 1 + items.count) % items.count; load()
        case 124 where items.count > 1: index = (index + 1) % items.count; load()
        default: super.keyDown(with: e)
        }
    }

    private func close() {
        token += 1
        animator = nil
        player?.player?.pause()
        player?.player = nil
        removeFromSuperview()
        Navigator.shared?.chat.composer.focus()
        DispatchQueue.main.async { Memory.trim() }
    }
}
