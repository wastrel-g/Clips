import AppKit
import CryptoKit

@MainActor
func checkMedia(_ directory: URL) throws {
    let bitmap = try unwrap(
        NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 1200, pixelsHigh: 300, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    let ctx = try unwrap(NSGraphicsContext(bitmapImageRep: bitmap))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ctx
    NSColor.white.setFill()
    NSRect(x: 0, y: 0, width: 1200, height: 300).fill()
    let style: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 92, weight: .medium), .foregroundColor: NSColor.black,
    ]
    ("CLIPS SAMPLE" as NSString).draw(at: NSPoint(x: 80, y: 100), withAttributes: style)
    NSGraphicsContext.restoreGraphicsState()
    let image = try unwrap(bitmap.representation(using: .png, properties: [:]))
    let location = directory.appendingPathComponent("sample.png")
    try image.write(to: location)
    try expect(Media.localImage(location, limit: image.count) == image, "bounded local image read")
    try expect(Media.localImage(location, limit: image.count - 1) == nil, "large image is skipped")
    let link = directory.appendingPathComponent("shortcut.png")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: location)
    try expect(Media.localImage(link, limit: 10 * mebibyte) == nil, "symbolic link ignored")
    let preview = try unwrap(Media.preview(image))
    let mini = try unwrap(NSBitmapImageRep(data: preview))
    try expect(max(mini.pixelsWide, mini.pixelsHigh) <= 192, "preview bound")
    try expect(Media.preview(Data([1, 2, 3])) == nil, "invalid image")
    let text = try unwrap(Media.recognize(image))
    try expect(text.uppercased().contains("SAMPLE"), "local Vision recognition")
    var p = Preferences()
    var body = Payload([[Flavor(BoardType.png.rawValue, image)]])
    try expect(Media.image(body, prefs: p) == image, "image detection")
    body.concealed = true
    try expect(Media.image(body, prefs: p) == nil, "no confidential OCR")
    body.concealed = false
    p.enabled.remove(.image)
    try expect(Media.image(body, prefs: p) == nil, "image filter respected")
    p.enabled.insert(.image)
    let lib = try Library(Vault(key: SymmetricKey(size: .bits256)))
    let id = try unwrap(lib.insert(body, prefs: p, thumbnail: preview))
    try lib.recognize(id, text: text, prefs: p)
    let session = try Session(library: lib, board: .withUniqueName(), defaults: nil, demo: true)
    try expect(session.rows(.history, matching: "sample").first?.clip?.id == id, "search by OCR")
    session.select(.recognized(id), pid: nil)
    let end = Date().addingTimeInterval(2)
    while session.pendingPaste && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
    try expect(session.board.string(forType: .string) == text, "copy only recognized text")
    try session.finish()
    try expect(Swatch.parse("#1234", prefs: p) != nil && Swatch.parse("bad-code", prefs: p) == nil, "hex validation")
    p.bareHex = false
    try expect(Swatch.parse("FFFFFF", prefs: p) == nil && Swatch.parse("#FFF", prefs: p) != nil, "hex prefix toggle")
    p.cssNames = true
    try expect(Swatch.parse("PaleTurquoise", prefs: p) != nil, "CSS name")
    try expect(Swatch.parse("rgba(10,32,55,0.5)", prefs: p)?.alphaComponent == 0.5, "alpha")
    try expect(Swatch.parse("hsl(180 75% 30%)", prefs: p) != nil, "HSL")
    try expect(Swatch.parse("rgb(nan 0 0)", prefs: p) == nil, "invalid number")
    p.colors = false
    try expect(Swatch.parse("#F0F", prefs: p) == nil, "disabled colors")
}
