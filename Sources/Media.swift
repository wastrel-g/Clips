import AppKit
import ImageIO
import UniformTypeIdentifiers
import Vision

enum Media {
    static func localImage(_ url: URL, limit: Int) -> Data? {
        guard url.isFileURL, (url.host ?? "").isEmpty || url.host == "localhost",
            ["jpg", "jpeg", "png", "bmp", "tiff", "tif", "heic", "heif", "webp", "gif"].contains(
                url.pathExtension.lowercased()),
            let values = try? url.resourceValues(forKeys: [
                .isRegularFileKey, .isSymbolicLinkKey, .volumeIsLocalKey, .fileSizeKey, .isUbiquitousItemKey,
            ]),
            values.isRegularFile == true, values.isSymbolicLink != true, values.volumeIsLocal == true,
            values.isUbiquitousItem != true, let size = values.fileSize, size > 0, size <= limit,
            let file = try? FileHandle(forReadingFrom: url)
        else { return nil }
        defer { try? file.close() }
        guard let data = try? file.read(upToCount: limit + 1), data.count == size else { return nil }
        return data
    }

    static func image(_ payload: Payload, prefs: Preferences) -> Data? {
        guard !payload.concealed, prefs.enabled.contains(.image) else { return nil }
        if payload.kind == .files {
            guard let url = payload.fileURLs.first else { return nil }
            return localImage(url, limit: prefs.itemSize * mebibyte)
        }
        return payload.items.lazy.compactMap { group in group.first { BoardType($0.type).kind == .image }?.bytes }.first
    }

    static func scaled(_ data: Data, pixels: Int) -> CGImage? {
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
            kCGImageSourceThumbnailMaxPixelSize: pixels,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
    static func preview(_ data: Data) -> Data? {
        guard let image = scaled(data, pixels: 192) else { return nil }
        let buffer = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(buffer, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.80] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? buffer as Data : nil
    }
    static func recognize(_ data: Data) -> String? {
        guard let image = scaled(data, pixels: 2600) else { return nil }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = true
        request.usesLanguageCorrection = true
        do {
            try VNImageRequestHandler(cgImage: image).perform([request])
            return String(
                (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n").prefix(
                    10000))
        } catch { return nil }
    }
}

@MainActor
final class ScreenshotWatcher: NSObject {
    private var query: NSMetadataQuery?
    private var started = Date()
    private var recent = [URL: Date]()
    var handler: ((URL) -> Void)?
    func setEnabled(_ enabled: Bool) {
        if enabled == (query != nil) { return }
        if let old = query {
            NotificationCenter.default.removeObserver(self, name: .NSMetadataQueryDidUpdate, object: old)
            NotificationCenter.default.removeObserver(self, name: .NSMetadataQueryDidFinishGathering, object: old)
            old.stop()
            query = nil
        }
        recent.removeAll()
        guard enabled else { return }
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
        if !search.start() { setEnabled(false) }
    }
    @objc private func changed(_ note: Notification) {
        guard let query, note.object as? NSMetadataQuery === query else { return }
        let initial = note.name == .NSMetadataQueryDidFinishGathering
        let added =
            (initial
                ? query.results as? [NSMetadataItem]
                : note.userInfo?[NSMetadataQueryUpdateAddedItemsKey] as? [NSMetadataItem]) ?? []
        let updated = note.userInfo?[NSMetadataQueryUpdateChangedItemsKey] as? [NSMetadataItem] ?? []
        recent = recent.filter { Date().timeIntervalSince($0.value) < 120 }
        for item in added + updated {
            guard let path = item.value(forAttribute: NSMetadataItemPathKey) as? String,
                let date = item.value(forAttribute: NSMetadataItemFSCreationDateKey) as? Date,
                date >= started, abs(date.timeIntervalSinceNow) < 15
            else { continue }
            let url = URL(fileURLWithPath: path)
            if recent[url] == nil {
                recent[url] = date
                handler?(url)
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
            let args = text[text.index(after: open)..<text.index(before: text.endIndex)].split {
                $0 == "," || $0 == "/" || $0.isWhitespace
            }
            guard (3...4).contains(args.count) else { return nil }
            func scalar(_ value: Substring, _ scale: Double) -> CGFloat? {
                let percent = value.hasSuffix("%")
                guard let n = Double(percent ? value.dropLast() : value), n.isFinite else { return nil }
                return CGFloat(min(1, max(0, n / (percent ? 100 : scale))))
            }
            guard let alpha = scalar(args.count == 4 ? args[3] : "1", 1) else { return nil }
            if fn.hasPrefix("rgb"), let r = scalar(args[0], 255), let g = scalar(args[1], 255),
                let b = scalar(args[2], 255)
            {
                return .init(srgbRed: r, green: g, blue: b, alpha: alpha)
            }
            if fn.hasPrefix("hsl"), let h = Double(args[0].replacingOccurrences(of: "deg", with: "")), h.isFinite,
                let s = scalar(args[1], 1), let l = scalar(args[2], 1)
            {
                let v = l + s * min(l, 1 - l)
                let hue = h.truncatingRemainder(dividingBy: 360)
                return .init(
                    calibratedHue: CGFloat((hue + 360).truncatingRemainder(dividingBy: 360) / 360),
                    saturation: v == 0 ? 0 : 2 * (1 - l / v), brightness: v, alpha: alpha)
            }
            return nil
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
