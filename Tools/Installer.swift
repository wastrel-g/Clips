import AppKit

// The two Finder items are live icons. Only the instruction, arrow and wave are artwork.
#if ARTWORK
    @main
#endif
struct InstallerDesign {
    static let width = 496
    static let height = 304
    static let iconY = 142
    static let iconSize = 88
    static let iconX = 143
    static let caption = "Created by wstrl"
    #if ARTWORK
        // Finder shows a single background image on every Mac, with a real drag target.
        static let heading = "Install Clips"
        static let hint = "Drag Clips to Applications"
    #else
        static let russian = Bundle.main.preferredLocalizations.first == "ru"
        static func text(_ en: String, _ ru: String) -> String { russian ? ru : en }
        static let heading = text("Install Clips", "Установка Clips")
        static let hint = text(
            "Drag Clips to Applications or press Return", "Перетащите Clips в «Программы» или нажмите Return")
        static let reveal = text("Show in Finder", "Показать в Finder")
        static let success = text("Clips is installed", "Приложение Clips установлено")
    #endif

    #if ARTWORK

        static func main() throws {
            let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
            for scale in [1, 2] {
                guard
                    let pixels = NSBitmapImageRep(
                        bitmapDataPlanes: nil, pixelsWide: width * scale, pixelsHigh: height * scale, bitsPerSample: 8,
                        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                        bytesPerRow: 0, bitsPerPixel: 0),
                    let graphics = NSGraphicsContext(bitmapImageRep: pixels)
                else { throw CocoaError(.fileWriteUnknown) }
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = graphics
                graphics.cgContext.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
                NSColor.white.setFill()
                NSRect(x: 0, y: 0, width: width, height: height).fill()
                wave(graphics.cgContext)
                label(heading, y: 33, size: 23, weight: .semibold, ink: 0x102640)
                label(hint, y: 65, size: 13, weight: .regular, ink: 0x526479)
                label(caption, y: CGFloat(height - 34), size: 12, weight: .medium, ink: 0x445C78, trailing: 21)
                arrow()
                NSGraphicsContext.restoreGraphicsState()
                pixels.size = NSSize(width: width, height: height)
                guard
                    let tiff = pixels.representation(
                        using: .tiff,
                        properties: [.compressionMethod: NSNumber(value: NSBitmapImageRep.TIFFCompression.lzw.rawValue)]
                    )
                else { throw CocoaError(.fileWriteUnknown) }
                try tiff.write(to: directory.appendingPathComponent(scale == 1 ? "Wave.tiff" : "Wave@2x.tiff"))
            }
            let layout = ["width": width, "height": height, "iconSize": iconSize, "iconY": iconY, "iconX": iconX]
            try JSONEncoder().encode(layout).write(to: directory.appendingPathComponent("layout.json"))
        }

    #endif

    static func color(_ rgb: Int) -> NSColor {
        NSColor(
            srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
    #if ARTWORK
        static func label(
            _ text: String, y: CGFloat, size: CGFloat, weight: NSFont.Weight, ink: Int, trailing: CGFloat? = nil
        ) {
            let line = NSAttributedString(
                string: text,
                attributes: [
                    .font: NSFont.systemFont(ofSize: size, weight: weight),
                    .foregroundColor: color(ink),
                ])
            let measured = line.size()
            let origin = trailing.map { CGFloat(width) - $0 - measured.width } ?? (CGFloat(width) - measured.width) / 2
            line.draw(
                at: CGPoint(
                    x: round(origin),
                    y: CGFloat(height) - y - measured.height))
        }
    #endif
    static func arrow() {
        let cx = CGFloat(width) / 2
        let cy = CGFloat(height - iconY)
        let path = NSBezierPath()
        path.lineWidth = 3.1
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.move(to: NSPoint(x: cx - 22, y: cy))
        path.line(to: NSPoint(x: cx + 22, y: cy))
        path.move(to: NSPoint(x: cx + 11, y: cy + 11))
        path.line(to: NSPoint(x: cx + 22, y: cy))
        path.line(to: NSPoint(x: cx + 11, y: cy - 11))
        color(0x1870CE).setStroke()
        path.stroke()
    }
    static func wave(_ context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        let scale = Double(width) / 704
        context.scaleBy(x: scale, y: scale)
        func bell(_ x: Double, _ center: Double, _ radius: Double) -> Double {
            let t = (x - center) / radius
            return exp(-t * t)
        }
        func dot(_ x: Double, _ y: Double, _ r: Double, _ opacity: Double, _ tone: Double) {
            guard r > 0.1, x > -r, x < 704 + r, y < 432 + r else { return }
            context.setFillColor(
                red: 0.007 + 0.016 * tone, green: 0.185 + 0.29 * tone,
                blue: 0.475 + 0.30 * tone, alpha: opacity)
            context.fillEllipse(in: CGRect(x: x - r, y: 432 - y - r, width: r * 2, height: r * 2))
        }
        // A faint second surface behind the dense part of the fold.
        for j in -12...16 {
            let v = Double(j) / 14
            for i in -12...105 {
                let x = Double(i) * 8.3 + 22 * sin(v * 2.5)
                let y = 359 + 65 * sin(x / 95 - 0.6 + 1.33 * v) + 118 * v
                let r = 3.2 * bell(x, 12, 277) * bell(v, -0.02, 1.2)
                dot(x, y, r, 0.085, 0.84)
            }
        }
        // Change the spacing as the surface turns towards or away from the viewer.
        for row in -13...20 {
            let v = row < 0 ? Double(row) / 13 : Double(row) / 20
            for i in -9...104 {
                let x0 = 8.42 * Double(i)
                let x = x0 - (14 + 35 * bell(x0, 265, 172)) * v + 10 * sin(x0 / 128 + 2.7 * v)
                let crest = 287 + 91 * bell(x, 211, 155) + 78 * bell(x, 568, 245)
                let fall = 140 + 16 * sin(x / 70) - 66 * bell(x, 254, 145) - 32 * bell(x, 620, 250)
                let rise = 91 * exp(-x / 336) + 12
                let y = crest + (v < 0 ? rise : fall) * v + 5.2 * sin(v * 5 + x / 104)
                let distance = max(0, 1 - max(0, x + v * 24) / 714)
                let clearance = min(1.0, max(0.0, (565 - x) / 152 + max(0.0, (369 - y) / 49)))
                let thickness = clearance * pow(distance, 1.2) * (v < 0 ? 0.72 - 0.21 * v : 1 - 0.20 * v)
                let tone = 0.33 + 0.29 * cos(v * 3.5 + x / 114) + 0.2 * sin(x / 153 + 0.1)
                dot(x, y, 3.32 * thickness, 0.97, tone)
            }
        }
    }
}
