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
    try checkEmptyOCR()
    var p = Preferences()
    var body = Payload([[Flavor(BoardType.png.rawValue, image)]])
    try expect(Media.image(body, prefs: p) == image, "image detection")
    body.concealed = true
    try expect(Media.image(body, prefs: p) == nil, "no confidential OCR")
    body.concealed = false
    p.enabled.remove(.image)
    try expect(Media.image(body, prefs: p) == nil, "image filter respected")
    p.enabled.insert(.image)
    let files = Payload(
        [location.deletingPathExtension().appendingPathExtension("txt"), location].map {
            [Flavor(BoardType.fileURL.rawValue, $0.dataRepresentation)]
        })
    try expect(!files.filesAvailable, "a group with a missing file cannot be pasted")
    let images = Media.images(files, prefs: p)
    try expect(images.entries.map(\.index) == [1] && images.entries.first?.data == image, "image after text file")
    let multiple = Payload(Array(repeating: body.items[0], count: 9))
    let automatic = Media.images(multiple, prefs: p)
    try expect(
        automatic.entries.count == 8 && Media.candidates(multiple).last == 8,
        "bounded recognition offers other images individually")
    let fallback = try Library(Vault(key: SymmetricKey(size: .bits256)))
    let group = try unwrap(fallback.insert(multiple, prefs: p, revision: automatic.revision, scannedImages: 8))
    let additional = try Session(library: fallback, board: .withUniqueName(), defaults: nil, demo: true)
    additional.prefs.ocr = true
    additional.copyImageText(group, index: 8)
    let timeout = Date().addingTimeInterval(10)
    while additional.pendingPaste && Date() < timeout { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
    try expect(
        additional.board.string(forType: .string)?.uppercased().contains("SAMPLE") == true, "copy text from ninth image"
    )
    try additional.finish()
    try checkDelayedScreenshot(directory, image)
    try checkDeferredImages(image: image, file: location)
    let both = Media.images(Payload(body.items + body.items), prefs: p)
    var previews = [Data]()
    let extracted = try unwrap(
        both.recognizeAll(firstImage: { bitmap in
            if let data = Media.preview(bitmap) { previews.append(data) }
        }))
    let fromOCR = try unwrap(previews.first.flatMap { NSBitmapImageRep(data: $0) })
    try expect(
        previews.count == 1 && fromOCR.pixelsWide == 192 && fromOCR.pixelsHigh == 48,
        "only first shared OCR bitmap is resized for its preview")
    var interrupted = false
    let canceled = both.recognizeAll(isCurrent: { !interrupted }, firstImage: { _ in interrupted = true })
    try expect(canceled == nil && interrupted, "revocation stops group before recognition")
    try expect(extracted.contains("1. ") && extracted.contains("2. "), "OCR preserves item numbers")
    var disabled = p
    disabled.ocr = false
    disabled.thumbnails = false
    try expect(Media.images(files, prefs: disabled).entries.isEmpty, "disable image access for both features")
    let versioned = try Library(Vault(key: SymmetricKey(size: .bits256)))
    let revision = try unwrap(images.revision)
    let fileID = try unwrap(versioned.insert(files, prefs: p, thumbnail: preview, revision: revision))
    try versioned.recognize(fileID, text: "FIRST", prefs: p, revision: revision)
    let small = try unwrap(mini.representation(using: .png, properties: [:]))
    try small.write(to: location, options: .atomic)
    let changed = try unwrap(Media.images(files, prefs: p).revision)
    try expect(revision != changed, "same URL with changed pixels")
    try versioned.insert(files, prefs: p, thumbnail: small, revision: changed)
    try versioned.recognize(fileID, text: "FIRST", prefs: p, revision: revision)
    try expect(
        versioned.records.count == 1 && versioned.records.first?.recognized == nil,
        "old OCR cannot overwrite the new revision")
    try versioned.recognize(fileID, text: "SECOND", prefs: p, revision: changed)
    try expect(
        versioned.records.first?.matches(SearchWords("second")) == true
            && versioned.records.first?.matches(SearchWords("first")) == false, "updated OCR index")
    try versioned.clearDerived()
    try expect(
        try versioned.records.first?.recognized == nil && versioned.records.first?.thumbnail == nil
            && versioned.payload(fileID) == files, "clear derived data only")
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

@MainActor
private func checkDelayedScreenshot(_ directory: URL, _ image: Data) throws {
    let path = directory.appendingPathComponent("delayed.png")
    let watcher = ScreenshotWatcher()
    var attempts = 0
    var captured = 0
    watcher.handler = { url, done in
        attempts += 1
        if let bytes = Media.localImage(url, limit: mebibyte), Media.scaled(bytes, pixels: 32) != nil {
            captured += 1
            done(.saved)
        } else {
            done(.retry)
        }
    }
    try Data().write(to: path)
    watcher.observe(path)
    try image.write(to: path, options: .atomic)
    watcher.observe(path)
    watcher.observe(path)
    RunLoop.main.run(until: Date().addingTimeInterval(0.50))
    try expect(
        attempts == 2 && captured == 1,
        "one complete screenshot after a partial first notification (attempts \(attempts), saved \(captured))")
    try image.write(to: path, options: .atomic)
    watcher.observe(path)
    try expect(captured == 2, "replaced screenshot with the same path")
    try Data().write(to: path)
    watcher.observe(path)
    watcher.setEnabled(false)
    try image.write(to: path, options: .atomic)
    RunLoop.main.run(until: Date().addingTimeInterval(0.5))
    try expect(captured == 2 && attempts == 4, "stopping the watcher cancels delayed retries")
}

private func checkEmptyOCR() throws {
    let bitmap = try unwrap(
        NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 1200, pixelsHigh: 300, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    let pixels = try unwrap(bitmap.bitmapData)
    pixels.initialize(repeating: 255, count: bitmap.bytesPerRow * bitmap.pixelsHigh)
    let data = try unwrap(bitmap.representation(using: .png, properties: [:]))
    let source = Payload([[Flavor(BoardType.png.rawValue, data)]])
    let p = Preferences()
    let images = Media.images(source, prefs: p)
    let empty = try unwrap(images.recognizeAll())
    try expect(empty.isEmpty, "successful OCR with no text is different from an error")
    let broken = Media.Images(entries: [(0, data), (1, Data([1, 2, 3]))], objectCount: 2)
    try expect(broken.recognizeAll() == nil, "partial failure must not cache an empty result")
    try expect(Media.Images(entries: [], objectCount: 0).recognizeAll() == nil, "no scan, no result")
    let vault = try Vault(key: SymmetricKey(size: .bits256))
    let l = try Library(vault)
    let revision = try unwrap(images.revision)
    let id = try unwrap(l.insert(source, prefs: p, revision: revision))
    try l.recognize(id, text: empty, prefs: p, revision: revision)
    let restored = try Library(vault)
    try restored.insert(source, prefs: p, revision: revision)
    try expect(restored.records.first?.recognized == "", "negative result survives duplicate and reopen")
    try restored.clearDerived()
    try expect(restored.records.first?.recognized == nil, "clearing OCR re-enables lookup")
    let readded = try unwrap(restored.insert(source, prefs: p, revision: revision))
    try restored.recognize(readded, text: empty, prefs: p, revision: revision)
    try expect(restored.records.first?.recognized == "", "successful second scan is cached")
    try restored.insert(source, prefs: p, revision: Data([1]))
    try expect(restored.records.first?.recognized == nil, "revision change re-enables lookup")
}
