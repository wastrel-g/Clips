import AppKit

@main
struct AppIcon {
    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for points in [16, 32, 128, 256, 512] {
            for retina in [false, true] {
                let px = retina ? points * 2 : points
                guard
                    let bitmap = NSBitmapImageRep(
                        bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                    let graphics = NSGraphicsContext(bitmapImageRep: bitmap)
                else { throw CocoaError(.fileWriteUnknown) }
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = graphics
                graphics.cgContext.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)
                draw(small: px <= 32)
                NSGraphicsContext.restoreGraphicsState()
                let file = "icon_\(points)x\(points)" + (retina ? "@2x" : "") + ".png"
                try bitmap.representation(using: .png, properties: [:])?.write(to: root.appendingPathComponent(file))
            }
        }
    }
    static func draw(small: Bool) {
        func color(_ rgb: Int, _ alpha: CGFloat = 1) -> NSColor {
            NSColor(
                srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: alpha)
        }
        func round(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ r: CGFloat) -> NSBezierPath {
            let path = NSBezierPath(
                roundedRect: NSRect(x: x, y: y, width: width, height: height), xRadius: r, yRadius: r)
            return path
        }
        func shade(_ path: NSBezierPath, _ rgb: Int, _ opacity: CGFloat, _ radius: CGFloat, _ y: CGFloat) {
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowOffset = NSSize(width: 0, height: y)
            shadow.shadowBlurRadius = radius
            shadow.shadowColor = color(rgb, opacity)
            shadow.set()
            color(rgb).setFill()
            path.fill()
            NSGraphicsContext.restoreGraphicsState()
        }
        func surface(_ path: NSBezierPath, _ colors: [Int], angle: CGFloat = -90) {
            NSGradient(colors: colors.map { color($0) })?.draw(in: path, angle: angle)
        }
        let base = round(100, 100, 824, 824, 184)
        shade(base, 0x001827, 0.28, 24, -15)
        surface(base, [0x67d9ff, 0x2189fa, 0x165bd8], angle: -70)
        color(0xffffff, 0.30).setStroke()
        base.lineWidth = 3
        base.stroke()
        NSGraphicsContext.saveGraphicsState()
        let tilt = NSAffineTransform()
        tilt.translateX(by: 493, yBy: 530)
        tilt.rotate(byDegrees: 12)
        tilt.translateX(by: -493, yBy: -530)
        tilt.concat()
        let back = round(257, 276, 432, 506, 64)
        shade(back, 0x06388a, 0.28, 26, -18)
        surface(back, [0xd6f6ff, 0x88cdff])
        NSGraphicsContext.restoreGraphicsState()
        let face = round(337, 215, 432, 517, 68)
        shade(face, 0x002e76, 0.4, 32, -21)
        surface(face, [0xffffff, 0xf0f6ff, 0xdbeaff], angle: -76)
        color(0xffffff, 0.8).setStroke()
        face.lineWidth = 4
        face.stroke()
        let tongue = round(443, 665, 220, 104, 42)
        shade(tongue, 0x31558d, 0.23, 9, -7)
        surface(tongue, [0xdaf6ff, 0xa9d9fb, 0x89bff0])
        color(0xffffff, 0.76).setStroke()
        tongue.lineWidth = 3
        tongue.stroke()
        color(0x3487d0).setFill()
        round(498, 707, 110, 21, 10).fill()
        for (i, w) in [266, 266, 167].enumerated() {
            if small && i == 2 { continue }
            let h: CGFloat = small ? 48 : 34
            let y = CGFloat(538 - i * (small ? 123 : 92))
            surface(round(417, y, CGFloat(w), h, h / 2), [0x498edb, 0x3280d5])
        }
    }
}
