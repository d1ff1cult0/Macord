// Draws Macord's icon: a cord, laid out as an M that ends in a speech bubble's tail.
// Usage: swift scripts/icon.swift out.iconset
import AppKit

func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let c = NSGraphicsContext.current!.cgContext
    c.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)
    let space = CGColorSpaceCreateDeviceRGB()
    func rgb(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor { CGColor(colorSpace: space, components: [r, g, b, a])! }
    func gradient(_ a: CGColor, _ b: CGColor) -> CGGradient { CGGradient(colorsSpace: space, colors: [a, b] as CFArray, locations: [0, 1])! }

    let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 186, cornerHeight: 186, transform: nil)
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: rgb(0, 0, 0, 0.3))
    c.addPath(tile); c.setFillColor(rgb(0.05, 0.25, 0.27)); c.fillPath()
    c.restoreGState()
    c.saveGState()
    c.addPath(tile); c.clip()
    c.drawLinearGradient(gradient(rgb(0.10, 0.45, 0.45), rgb(0.03, 0.17, 0.22)), start: CGPoint(x: 300, y: 924), end: CGPoint(x: 700, y: 100), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    c.restoreGState()

    // Start, then control, control and end of every curve.
    let start = CGPoint(x: 262, y: 318)
    let curves: [[CGPoint]] = [
        [(262, 520), (272, 706), (386, 706)], [(486, 706), (446, 452), (512, 452)], [(578, 452), (538, 706), (638, 706)],
        [(752, 706), (762, 560), (762, 450)], [(762, 356), (716, 306), (628, 300)],
    ].map { $0.map { CGPoint(x: $0.0, y: $0.1) } }
    let cord = CGMutablePath()
    cord.move(to: start)
    for k in curves { cord.addCurve(to: k[2], control1: k[0], control2: k[1]) }
    let width: CGFloat = 78
    let body = cord.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 1)
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -14), blur: 26, color: rgb(0, 0.05, 0.08, 0.55))
    c.addPath(body); c.setFillColor(rgb(0.98, 0.62, 0.38)); c.fillPath()
    c.restoreGState()
    c.saveGState()
    c.addPath(body); c.clip()
    c.drawLinearGradient(gradient(rgb(1.0, 0.80, 0.55), rgb(0.94, 0.42, 0.30)), start: CGPoint(x: 400, y: 740), end: CGPoint(x: 620, y: 250), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    // The twist: slanted strands at even steps along the cord.
    if px >= 64 {
        var points: [CGPoint] = [], from = start
        for k in curves {
            for i in 0..<200 {
                let t = CGFloat(i) / 200, u = 1 - t
                func mix(_ f: (CGPoint) -> CGFloat) -> CGFloat { u * u * u * f(from) + 3 * u * u * t * f(k[0]) + 3 * u * t * t * f(k[1]) + t * t * t * f(k[2]) }
                points.append(CGPoint(x: mix(\.x), y: mix(\.y)))
            }
            from = k[2]
        }
        var along: [CGFloat] = [0]
        for i in 1..<points.count { along.append(along[i - 1] + hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y)) }
        func edge(_ s: CGFloat, _ side: CGFloat) -> CGPoint {
            let i = min(max(1, along.firstIndex { $0 >= s } ?? points.count - 1), points.count - 1)
            let d = CGPoint(x: points[i].x - points[i - 1].x, y: points[i].y - points[i - 1].y), n = max(hypot(d.x, d.y), 0.001)
            return CGPoint(x: points[i].x - d.y / n * side, y: points[i].y + d.x / n * side)
        }
        c.setLineCap(.round)
        for (shift, color, w) in [(CGFloat(0), rgb(0.50, 0.13, 0.12, 0.42), CGFloat(9)), (9, rgb(1, 0.95, 0.85, 0.35), 5)] {
            c.setStrokeColor(color); c.setLineWidth(w)
            var s: CGFloat = 10
            while s < along.last! - 30 {
                c.move(to: edge(s + shift, -width / 2 - 4))
                c.addCurve(to: edge(s + 62 + shift, width / 2 + 4), control1: edge(s + 8 + shift, -width / 5), control2: edge(s + 54 + shift, width / 5))
                c.strokePath()
                s += 46
            }
        }
    }
    c.restoreGState()
    return rep.representation(using: .png, properties: [:])!
}

let out = CommandLine.arguments[1]
try! FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
for s in [16, 32, 128, 256, 512] {
    try! draw(s).write(to: URL(fileURLWithPath: "\(out)/icon_\(s)x\(s).png"))
    try! draw(s * 2).write(to: URL(fileURLWithPath: "\(out)/icon_\(s)x\(s)@2x.png"))
}
