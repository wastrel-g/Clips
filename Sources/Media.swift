import AppKit
import CryptoKit
import ImageIO
import UniformTypeIdentifiers
import Vision

enum Media {
    private static let imageExtensions: Set<String> = [
        "jpg", "jpeg", "png", "bmp", "tiff", "tif", "heic", "heif", "webp", "gif",
    ]
    static func isImageName(_ name: String) -> Bool {
        imageExtensions.contains((name as NSString).pathExtension.lowercased())
    }
    static func candidates(_ payload: Payload) -> [Int] {
        guard payload.items.count > 1, !payload.concealed else { return [] }
        return payload.items.indices.filter { i in
            payload.items[i].contains { representation in
                let type = BoardType(representation.type)
                if type.kind == .image { return true }
                guard !payload.remote, type == .fileURL, let url = Payload.localFile(representation.bytes) else {
                    return false
                }
                return imageExtensions.contains(url.pathExtension.lowercased())
            }
        }
    }

    static func localImage(_ url: URL, limit: Int) -> Data? {
        guard url.isFileURL, (url.host ?? "").isEmpty || url.host == "localhost",
            imageExtensions.contains(url.pathExtension.lowercased()),
            let before = FileStamp(url.path), before.size > 0, before.size <= limit
        else { return nil }
        // An NSURL may still cache metadata for an earlier file at the same path.
        let current = URL(fileURLWithPath: url.path, isDirectory: false)
        guard
            let values = try? current.resourceValues(forKeys: [
                .isRegularFileKey, .isSymbolicLinkKey, .volumeIsLocalKey, .fileSizeKey, .isUbiquitousItemKey,
            ]),
            values.isRegularFile == true, values.isSymbolicLink != true, values.volumeIsLocal == true,
            values.isUbiquitousItem != true, let size = values.fileSize, size > 0, size <= limit
        else { return nil }
        // Never follow a replacement symlink or block on a FIFO between stat and open.
        let fd = open(current.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        guard FileStamp(descriptor: fd) == before, let data = try? file.read(upToCount: limit + 1),
            data.count == size, FileStamp(descriptor: fd) == before, FileStamp(url.path) == before
        else {
            return nil
        }
        return data
    }

    struct Images {
        let entries: [(index: Int, data: Data)]
        let objectCount: Int
        var revision: Data? {
            guard !entries.isEmpty else { return nil }
            var hash = SHA256()
            for item in entries {
                hash.update(data: Data("\(item.index):\(item.data.count):".utf8))
                hash.update(data: item.data)
            }
            return Data(hash.finalize())
        }
        // The first oriented bitmap also supplies the thumbnail. Release each
        // group member before decoding the next and honor cancellation between them.
        func recognizeAll(
            isCurrent: () -> Bool = { true }, firstImage: (CGImage) -> Void = { _ in }
        ) -> String? {
            guard !entries.isEmpty else { return nil }
            var parts = [String]()
            var complete = true
            for (position, item) in entries.enumerated() {
                guard isCurrent() else { return nil }
                let recognized: String? = autoreleasepool {
                    guard let image = Media.ocrBitmap(item.data), isCurrent() else { return nil }
                    if position == 0 { firstImage(image) }
                    return Media.recognize(image, isCurrent: isCurrent)
                }
                guard let value = recognized else {
                    complete = false
                    continue
                }
                guard !value.isEmpty else { continue }
                let prefix = objectCount > 1 ? "\(item.index + 1). " : ""
                parts.append(prefix + value)
            }
            // nil means retryable. An empty string records a successful scan with no text
            // for this image revision. The caller already invalidates it on media changes.
            if !complete { return nil }
            return parts.joined(separator: "\n")
        }
    }

    /// Take one representation per object. Both bounds apply to the entire copy.
    static func images(_ payload: Payload, prefs: Preferences) -> Images {
        var entries = [(Int, Data)]()
        var budget = prefs.itemSize * mebibyte
        if !payload.concealed, prefs.enabled.contains(.image), prefs.ocr || prefs.thumbnails {
            for (index, group) in payload.items.enumerated() {
                if entries.count >= 8 || budget <= 0 { break }
                var bytes = group.first(where: { BoardType($0.type).kind == .image })?.bytes
                if bytes == nil, !payload.remote, let file = group.first(where: { BoardType($0.type) == .fileURL }),
                    let url = Payload.localFile(file.bytes)
                {
                    bytes = localImage(url, limit: budget)
                }
                if let bytes, !bytes.isEmpty, bytes.count <= budget {
                    entries.append((index, bytes))
                    budget -= bytes.count
                }
            }
        }
        return Images(entries: entries, objectCount: payload.items.count)
    }

    static func image(_ payload: Payload, prefs: Preferences) -> Data? {
        images(payload, prefs: prefs).entries.first?.data
    }

    static func scaled(_ data: Data, pixels: Int) -> CGImage? {
        decode(data) { _, _ in pixels }
    }

    private static func ocrBitmap(_ data: Data) -> CGImage? {
        // Preserve small glyphs across very wide/tall screenshots. A strip
        // at the higher limit still has fewer than 2.8 million pixels.
        decode(data) { w, h in max(w, h) >= 6 * min(w, h) ? 4096 : 2560 }
    }

    private static func decode(_ data: Data, limit: (Int, Int) -> Int) -> CGImage? {
        #if METRICS
            Counts.tick(1)
        #endif
        guard
            let source = CGImageSourceCreateWithData(
                data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let w = properties[kCGImagePropertyPixelWidth] as? Int,
            let h = properties[kCGImagePropertyPixelHeight] as? Int,
            w > 0, h > 0, w <= 64000, h <= 64000, w * h <= 80_000_000
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: limit(w, h),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
    // Only the small, internally generated JPEG is eligible for synchronous
    // drawing. Unopened menu entries retain neither a decoder nor a bitmap.
    private static func thumbnailSource(_ bytes: Data) -> CGImageSource? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard bytes.count <= 512 * 1024, let source = CGImageSourceCreateWithData(bytes as CFData, options),
            CGImageSourceGetType(source) as String? == UTType.jpeg.identifier
        else { return nil }
        return source
    }

    static func thumbnailSize(_ bytes: Data) -> CGSize? {
        autoreleasepool {
            guard let source = thumbnailSource(bytes),
                let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                let w = info[kCGImagePropertyPixelWidth] as? Int, (1...192).contains(w),
                let h = info[kCGImagePropertyPixelHeight] as? Int, (1...192).contains(h)
            else { return nil }
            return CGSize(width: w, height: h)
        }
    }

    static func menuThumbnail(_ bytes: Data) -> CGImage? {
        guard let source = thumbnailSource(bytes), let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
            (1...192).contains(image.width), (1...192).contains(image.height)
        else { return nil }
        return image
    }

    static func preview(_ data: Data) -> Data? {
        scaled(data, pixels: 192).flatMap(preview)
    }
    static func preview(_ image: CGImage) -> Data? {
        #if METRICS
            Counts.tick(3)
        #endif
        let buffer = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(buffer, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(
            dest, image,
            [kCGImageDestinationImageMaxPixelSize: 192, kCGImageDestinationLossyCompressionQuality: 0.80]
                as CFDictionary)
        return CGImageDestinationFinalize(dest) ? buffer as Data : nil
    }
    static func recognize(_ data: Data, isCurrent: () -> Bool = { true }) -> String? {
        guard isCurrent(), let image = ocrBitmap(data) else { return nil }
        return recognize(image, isCurrent: isCurrent)
    }

    private static func recognize(_ image: CGImage, isCurrent: () -> Bool) -> String? {
        guard isCurrent() else { return nil }
        var result = ""
        for region in textRegions(image) {
            guard isCurrent(), let part = autoreleasepool(invoking: { readText(region) }), isCurrent() else {
                return nil
            }
            if !part.isEmpty {
                if !result.isEmpty { result += "\n" }
                result += part
                guard result.utf8.count <= 2 * mebibyte else { return nil }
            }
        }
        return result
    }

    // Only trim pixels identical to the corner, including alpha. No luminance
    // threshold that could erase a faint character. Never crop the preview.
    private static func textRegions(_ image: CGImage) -> [CGImage] {
        let w = image.width
        let h = image.height
        let stride = image.bytesPerRow
        guard image.bitsPerPixel == 32, stride >= w * 4, let data = image.dataProvider?.data,
            CFDataGetLength(data) >= h * stride, let base = CFDataGetBytePtr(data)
        else { return [image] }
        let bytes = UnsafeRawPointer(base)
        let background = bytes.loadUnaligned(as: UInt32.self)
        let blank = [UInt32](repeating: background, count: w)
        let strip = max(w, h) >= 6 * min(w, h) && max(w, h) > 960
        var occupied = [Bool](repeating: false, count: strip ? max(w, h) : 0)
        var left = w
        var right = 0
        var top = h
        var bottom = 0
        blank.withUnsafeBytes { sample in
            for y in 0..<h {
                let row = bytes.advanced(by: y * stride)
                if memcmp(sample.baseAddress!, row, w * 4) == 0 { continue }
                if strip {
                    if w > h {
                        for x in 0..<w where row.loadUnaligned(fromByteOffset: x * 4, as: UInt32.self) != background {
                            occupied[x] = true
                        }
                    } else {
                        occupied[y] = true
                    }
                }
                top = min(top, y)
                bottom = y + 1
                var x = 0
                while x < left && row.loadUnaligned(fromByteOffset: x * 4, as: UInt32.self) == background { x += 1 }
                left = x
                x = w
                while x > right && row.loadUnaligned(fromByteOffset: (x - 1) * 4, as: UInt32.self) == background {
                    x -= 1
                }
                right = x
            }
        }
        guard top < bottom && left < right else { return [] }
        let bounds = CGRect(x: 0, y: 0, width: w, height: h)
        let padding: CGFloat = strip || max(w, h) < 1200 ? 32 : 64
        let sections = splitStrip(occupied, within: w > h ? left..<right : top..<bottom)
        var regions = [CGImage]()
        for section in sections {
            let x = w > h ? section : left..<right
            let y = w > h ? top..<bottom : section
            let box = CGRect(x: x.lowerBound, y: y.lowerBound, width: x.count, height: y.count)
                .insetBy(dx: -padding, dy: -padding).intersection(bounds)
            guard let crop = box == bounds ? image : image.cropping(to: box) else { return [image] }
            regions.append(crop)
        }
        return regions
    }

    // A long strip can contain several distant labels. Split only inside
    // completely blank gutters, in reading order, with bounded Vision work.
    private static func splitStrip(_ occupied: [Bool], within range: Range<Int>) -> [Range<Int>] {
        guard !occupied.isEmpty, range.count > 960 else { return [range] }
        var sections = [Range<Int>]()
        var start = range.lowerBound
        var previous = start
        for offset in range where occupied[offset] {
            if offset - previous > 64 && sections.count < 7 {
                sections.append(start..<(previous + 1))
                start = offset
            }
            previous = offset
        }
        sections.append(start..<range.upperBound)
        return sections
    }

    private static func readText(_ image: CGImage) -> String? {
        // Small type benefits from interpolation before recognition. Bound
        // this extra allocation to tiny regions and release it per request.
        var input = image
        if image.height <= 64 && image.width <= 640,
            let context = CGContext(
                data: nil, width: image.width * 2, height: image.height * 2,
                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        {
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: context.width, height: context.height))
            input = context.makeImage() ?? image
        }
        let request = VNRecognizeTextRequest()
        #if METRICS
            Counts.tick(2)
        #endif
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = true
        request.usesLanguageCorrection = true
        do {
            try VNImageRequestHandler(cgImage: input).perform([request])
            let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
            return text.utf8.count <= 2 * mebibyte ? text : nil
        } catch { return nil }
    }
}

@MainActor
final class ScreenshotWatcher: NSObject {
    private var query: NSMetadataQuery?
    private var started = Date()
    private var recent = [URL: FileStamp]()
    private var inFlight = [URL: UUID]()
    private var generation = 0
    enum Result { case saved, retry, skip }
    var handler: ((URL, @escaping @MainActor @Sendable (Result) -> Void) -> Void)?
    @discardableResult func setEnabled(_ enabled: Bool) -> Bool {
        if enabled && query != nil { return true }
        if let old = query {
            NotificationCenter.default.removeObserver(self, name: .NSMetadataQueryDidUpdate, object: old)
            NotificationCenter.default.removeObserver(self, name: .NSMetadataQueryDidFinishGathering, object: old)
            old.stop()
            query = nil
        }
        recent.removeAll()
        inFlight.removeAll()
        generation += 1
        guard enabled else { return true }
        let search = NSMetadataQuery()
        started = Date()
        search.searchScopes = [NSMetadataQueryLocalComputerScope]
        search.predicate = NSPredicate(
            format: "kMDItemIsScreenCapture == 1 AND kMDItemFSCreationDate >= %@", started as NSDate)
        search.notificationBatchingInterval = 0.3
        NotificationCenter.default.addObserver(
            self, selector: #selector(changed(_:)), name: .NSMetadataQueryDidUpdate, object: search)
        NotificationCenter.default.addObserver(
            self, selector: #selector(changed(_:)), name: .NSMetadataQueryDidFinishGathering, object: search)
        query = search
        if !search.start() {
            setEnabled(false)
            return false
        }
        return true
    }
    @objc private func changed(_ note: Notification) {
        guard let query, note.object as? NSMetadataQuery === query else { return }
        let initial = note.name == .NSMetadataQueryDidFinishGathering
        let added =
            (initial
                ? query.results as? [NSMetadataItem]
                : note.userInfo?[NSMetadataQueryUpdateAddedItemsKey] as? [NSMetadataItem]) ?? []
        let updated = note.userInfo?[NSMetadataQueryUpdateChangedItemsKey] as? [NSMetadataItem] ?? []
        for item in added + updated {
            guard let path = item.value(forAttribute: NSMetadataItemPathKey) as? String,
                let date = item.value(forAttribute: NSMetadataItemFSCreationDateKey) as? Date,
                date >= started
            else { continue }
            observe(URL(fileURLWithPath: path))
        }
    }

    func observe(_ url: URL, attempt: Int = 0) {
        guard inFlight[url] == nil, let handler else { return }
        let current = FileStamp(url.path)
        if let current, recent[url] == current { return }
        let ticket = UUID()
        inFlight[url] = ticket
        let cycle = generation
        handler(url) { [weak self] result in
            guard let self, inFlight[url] == ticket, cycle == generation else { return }
            inFlight[url] = nil
            guard result != .skip else { return }
            if result == .saved, let current, FileStamp(url.path) == current {
                if recent.count >= 2048, let first = recent.keys.first { recent.removeValue(forKey: first) }
                recent[url] = current
            } else if attempt < 4 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4 * Double(attempt + 1)) { [weak self] in
                    guard let self, cycle == self.generation else { return }
                    self.observe(url, attempt: attempt + 1)
                }
            }
        }
    }
}

enum Swatch {
    static func parse(_ raw: String, prefs: Preferences) -> NSColor? {
        guard prefs.colors, raw.utf8.count <= 128 else { return nil }
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if prefs.cssNames, let code = cssNamedColors[text] { text = code }
        if let open = text.firstIndex(of: "("), text.last == ")" {
            let fn = text.prefix(upTo: open)
            guard ["rgb", "rgba", "hsl", "hsla"].contains(String(fn)) else { return nil }
            let body = String(text[text.index(after: open)..<text.index(before: text.endIndex)])
            let legacy = body.contains(",")
            let rgb = fn.hasPrefix("rgb")
            var args = [String]()
            var alphaValue = "1"
            if legacy {
                guard !body.contains("/") else { return nil }
                args = body.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                if args.count == 4 { alphaValue = args.removeLast() }
                guard args.count == 3 else { return nil }
                if rgb {
                    guard Set(args.map { $0.hasSuffix("%") }).count == 1 else { return nil }
                } else if !args[1].hasSuffix("%") || !args[2].hasSuffix("%") {
                    return nil
                }
            } else {
                let segments = body.components(separatedBy: "/")
                guard segments.count <= 2 else { return nil }
                if segments.count == 2 { alphaValue = segments[1].trimmingCharacters(in: .whitespacesAndNewlines) }
                args = segments[0].split(whereSeparator: \.isWhitespace).map(String.init)
                guard args.count == 3 else { return nil }
            }
            func number(_ string: String) -> Double? {
                if string == "none" && !legacy { return 0 }
                guard !string.isEmpty,
                    string.utf8.allSatisfy({ (48...57).contains($0) || [43, 45, 46, 101].contains($0) }),
                    !string.hasSuffix("."), !string.contains(".e"), let v = Double(string), v.isFinite
                else { return nil }
                return v
            }
            func scalar(_ value: String, _ scale: Double) -> Double? {
                let percent = value.hasSuffix("%")
                if percent && value == "none%" { return nil }
                guard let n = number(percent ? String(value.dropLast()) : value) else { return nil }
                let ratio = n / (percent ? 100 : scale)
                guard (0...1).contains(ratio) else { return nil }
                return ratio
            }
            guard let alpha = scalar(alphaValue, 1) else { return nil }
            if rgb {
                guard let r = scalar(args[0], 255), let g = scalar(args[1], 255), let b = scalar(args[2], 255) else {
                    return nil
                }
                return .init(srgbRed: r, green: g, blue: b, alpha: alpha)
            }
            let units: [(String, Double)] = [
                ("deg", 360), ("grad", 400), ("turn", 1), ("rad", Double.pi * 2), ("", 360),
            ]
            guard let (suffix, cycle) = units.first(where: { $0.0.isEmpty || args[0].hasSuffix($0.0) }),
                let angle = number(String(args[0].dropLast(suffix.count))),
                let s = scalar(args[1], 100), let light = scalar(args[2], 100)
            else { return nil }
            let hue = angle.truncatingRemainder(dividingBy: cycle) / cycle
            let a = s * min(light, 1 - light)
            func channel(_ offset: Double) -> Double {
                let k = (offset + (hue + 1) * 12).truncatingRemainder(dividingBy: 12)
                return light - a * max(-1, min(k - 3, 9 - k, 1))
            }
            return .init(srgbRed: channel(0), green: channel(8), blue: channel(4), alpha: alpha)
        }
        if text.hasPrefix("#") { text.removeFirst() } else if !prefs.bareHex { return nil }
        guard [3, 4, 6, 8].contains(text.count), text.allSatisfy(\.isHexDigit) else { return nil }
        if text.count <= 4 { text = text.map { "\($0)\($0)" }.joined() }
        if text.count == 6 { text += "ff" }
        guard let n = UInt32(text, radix: 16) else { return nil }
        func channel(_ shift: Int) -> CGFloat { CGFloat((n >> shift) & 255) / 255 }
        return NSColor(srgbRed: channel(24), green: channel(16), blue: channel(8), alpha: channel(0))
    }
}

// sRGB values from CSS Color 4, https://www.w3.org/TR/css-color-4/#named-colors
private let cssNamedColors: [String: String] = [
    "aliceblue": "#f0f8ff",
    "antiquewhite": "#faebd7",
    "aqua": "#00ffff",
    "aquamarine": "#7fffd4",
    "azure": "#f0ffff",
    "beige": "#f5f5dc",
    "bisque": "#ffe4c4",
    "black": "#000000",
    "blanchedalmond": "#ffebcd",
    "blue": "#0000ff",
    "blueviolet": "#8a2be2",
    "brown": "#a52a2a",
    "burlywood": "#deb887",
    "cadetblue": "#5f9ea0",
    "chartreuse": "#7fff00",
    "chocolate": "#d2691e",
    "coral": "#ff7f50",
    "cornflowerblue": "#6495ed",
    "cornsilk": "#fff8dc",
    "crimson": "#dc143c",
    "cyan": "#00ffff",
    "darkblue": "#00008b",
    "darkcyan": "#008b8b",
    "darkgoldenrod": "#b8860b",
    "darkgray": "#a9a9a9",
    "darkgreen": "#006400",
    "darkgrey": "#a9a9a9",
    "darkkhaki": "#bdb76b",
    "darkmagenta": "#8b008b",
    "darkolivegreen": "#556b2f",
    "darkorange": "#ff8c00",
    "darkorchid": "#9932cc",
    "darkred": "#8b0000",
    "darksalmon": "#e9967a",
    "darkseagreen": "#8fbc8f",
    "darkslateblue": "#483d8b",
    "darkslategray": "#2f4f4f",
    "darkslategrey": "#2f4f4f",
    "darkturquoise": "#00ced1",
    "darkviolet": "#9400d3",
    "deeppink": "#ff1493",
    "deepskyblue": "#00bfff",
    "dimgray": "#696969",
    "dimgrey": "#696969",
    "dodgerblue": "#1e90ff",
    "firebrick": "#b22222",
    "floralwhite": "#fffaf0",
    "forestgreen": "#228b22",
    "fuchsia": "#ff00ff",
    "gainsboro": "#dcdcdc",
    "ghostwhite": "#f8f8ff",
    "gold": "#ffd700",
    "goldenrod": "#daa520",
    "gray": "#808080",
    "green": "#008000",
    "greenyellow": "#adff2f",
    "grey": "#808080",
    "honeydew": "#f0fff0",
    "hotpink": "#ff69b4",
    "indianred": "#cd5c5c",
    "indigo": "#4b0082",
    "ivory": "#fffff0",
    "khaki": "#f0e68c",
    "lavender": "#e6e6fa",
    "lavenderblush": "#fff0f5",
    "lawngreen": "#7cfc00",
    "lemonchiffon": "#fffacd",
    "lightblue": "#add8e6",
    "lightcoral": "#f08080",
    "lightcyan": "#e0ffff",
    "lightgoldenrodyellow": "#fafad2",
    "lightgray": "#d3d3d3",
    "lightgreen": "#90ee90",
    "lightgrey": "#d3d3d3",
    "lightpink": "#ffb6c1",
    "lightsalmon": "#ffa07a",
    "lightseagreen": "#20b2aa",
    "lightskyblue": "#87cefa",
    "lightslategray": "#778899",
    "lightslategrey": "#778899",
    "lightsteelblue": "#b0c4de",
    "lightyellow": "#ffffe0",
    "lime": "#00ff00",
    "limegreen": "#32cd32",
    "linen": "#faf0e6",
    "magenta": "#ff00ff",
    "maroon": "#800000",
    "mediumaquamarine": "#66cdaa",
    "mediumblue": "#0000cd",
    "mediumorchid": "#ba55d3",
    "mediumpurple": "#9370db",
    "mediumseagreen": "#3cb371",
    "mediumslateblue": "#7b68ee",
    "mediumspringgreen": "#00fa9a",
    "mediumturquoise": "#48d1cc",
    "mediumvioletred": "#c71585",
    "midnightblue": "#191970",
    "mintcream": "#f5fffa",
    "mistyrose": "#ffe4e1",
    "moccasin": "#ffe4b5",
    "navajowhite": "#ffdead",
    "navy": "#000080",
    "oldlace": "#fdf5e6",
    "olive": "#808000",
    "olivedrab": "#6b8e23",
    "orange": "#ffa500",
    "orangered": "#ff4500",
    "orchid": "#da70d6",
    "palegoldenrod": "#eee8aa",
    "palegreen": "#98fb98",
    "paleturquoise": "#afeeee",
    "palevioletred": "#db7093",
    "papayawhip": "#ffefd5",
    "peachpuff": "#ffdab9",
    "peru": "#cd853f",
    "pink": "#ffc0cb",
    "plum": "#dda0dd",
    "powderblue": "#b0e0e6",
    "purple": "#800080",
    "rebeccapurple": "#663399",
    "red": "#ff0000",
    "rosybrown": "#bc8f8f",
    "royalblue": "#4169e1",
    "saddlebrown": "#8b4513",
    "salmon": "#fa8072",
    "sandybrown": "#f4a460",
    "seagreen": "#2e8b57",
    "seashell": "#fff5ee",
    "sienna": "#a0522d",
    "silver": "#c0c0c0",
    "skyblue": "#87ceeb",
    "slateblue": "#6a5acd",
    "slategray": "#708090",
    "slategrey": "#708090",
    "snow": "#fffafa",
    "springgreen": "#00ff7f",
    "steelblue": "#4682b4",
    "tan": "#d2b48c",
    "teal": "#008080",
    "thistle": "#d8bfd8",
    "tomato": "#ff6347",
    "transparent": "#00000000",
    "turquoise": "#40e0d0",
    "violet": "#ee82ee",
    "wheat": "#f5deb3",
    "white": "#ffffff",
    "whitesmoke": "#f5f5f5",
    "yellow": "#ffff00",
    "yellowgreen": "#9acd32",
]
