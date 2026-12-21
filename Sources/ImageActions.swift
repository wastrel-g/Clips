import AppKit
import CoreImage.CIFilterBuiltins
import ImageIO
import UniformTypeIdentifiers

enum ImageFormat: String, CaseIterable, Sendable {
    case png = "PNG"
    case jpeg = "JPEG"
    case webp = "WebP"
    var fileExtension: String { self == .jpeg ? "jpg" : rawValue.lowercased() }
    var type: String {
        switch self {
        case .png: return UTType.png.identifier
        case .jpeg: return UTType.jpeg.identifier
        case .webp: return UTType.webP.identifier
        }
    }

    private static let destinations = Set(CGImageDestinationCopyTypeIdentifiers() as? [String] ?? [])
    static var systemWebP: Bool { destinations.contains(ImageFormat.webp.type) }

    func encode(_ source: CGImage, quality: Int = 82) throws -> Data {
        if self == .webp && !Self.systemWebP { return try LosslessWebP.encode(source) }
        let buffer = NSMutableData()
        guard let sink = CGImageDestinationCreateWithData(buffer, type as CFString, 1, nil) else {
            throw Issue.processing
        }
        var image = source
        var options = [CFString: Any]()
        if self == .jpeg {
            let frame = CGRect(x: 0, y: 0, width: source.width, height: source.height)
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                let surface = CGContext(
                    data: nil, width: source.width, height: source.height, bitsPerComponent: 8, bytesPerRow: 0,
                    space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { throw Issue.processing }
            surface.setFillColor(CGColor(gray: 1, alpha: 1))
            surface.fill(frame)
            surface.draw(source, in: frame)
            guard let flattened = surface.makeImage() else { throw Issue.processing }
            image = flattened
            options[kCGImageDestinationLossyCompressionQuality] = Double(max(1, min(100, quality))) / 100
        }
        CGImageDestinationAddImage(sink, image, options as CFDictionary)
        guard CGImageDestinationFinalize(sink) else { throw Issue.processing }
        return buffer as Data
    }
}

struct EncodedImage: Sendable {
    let format: ImageFormat
    let bytes: Data
    let width: Int
    let height: Int
    var description: String { "\(format.rawValue)  ·  \(width) × \(height)  ·  \(formatBytes(bytes.count))" }
    var payload: Payload { Payload([[Flavor(format.type, bytes)]]) }

    init(image: CGImage, format: ImageFormat, quality: Int = 82) throws {
        self.format = format
        width = image.width
        height = image.height
        try Task.checkCancellation()
        bytes = try format.encode(image, quality: quality)
        try Task.checkCancellation()
        guard let check = CGImageSourceCreateWithData(bytes as CFData, nil),
            let info = CGImageSourceCopyPropertiesAtIndex(check, 0, nil) as? [CFString: Any],
            info[kCGImagePropertyPixelWidth] as? Int == width, info[kCGImagePropertyPixelHeight] as? Int == height
        else { throw Issue.processing }
    }
}

struct ImageRecipe: Sendable {
    var format = ImageFormat.png
    var edge = 2048
    var quality = 82

    func apply(_ data: Data) throws -> EncodedImage {
        guard (1...8192).contains(edge), (1...100).contains(quality),
            let source = CGImageSourceCreateWithData(
                data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
            let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let w = info[kCGImagePropertyPixelWidth] as? Int, let h = info[kCGImagePropertyPixelHeight] as? Int,
            w > 0, h > 0, w <= 64000, h <= 64000, w * h <= 80_000_000
        else { throw Issue.processing }
        let scale = min(1.0, Double(edge) / Double(max(w, h)))
        guard Int(ceil(Double(w) * scale)) * Int(ceil(Double(h) * scale)) <= 12_000_000 else { throw Issue.tooLarge }
        guard let image = Media.scaled(data, pixels: min(edge, max(w, h))), image.width * image.height <= 12_000_000
        else { throw Issue.processing }
        return try EncodedImage(image: image, format: format, quality: quality)
    }
}

enum LocalQR {
    static let maxBytes = 1200
    static func generate(_ value: String) throws -> EncodedImage {
        guard !value.isEmpty, value.utf8.count <= maxBytes else { throw Issue.xml(tr("qr.limit", maxBytes)) }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(value.utf8)
        filter.correctionLevel = "M"
        guard let code = filter.outputImage else { throw Issue.processing }
        let modules = Int(code.extent.width) + 8
        let scale = max(4, min(18, 768 / modules))
        let extent = CGRect(x: 0, y: 0, width: modules * scale, height: modules * scale)
        let context = CIContext(options: [.useSoftwareRenderer: true, .cacheIntermediates: false])
        guard let data = context.createCGImage(code, from: code.extent),
            let surface = CGContext(
                data: nil, width: modules * scale, height: modules * scale, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { throw Issue.processing }
        surface.interpolationQuality = .none
        surface.setShouldAntialias(false)
        surface.setFillColor(gray: 1, alpha: 1)
        surface.fill(extent)
        surface.draw(data, in: extent.insetBy(dx: CGFloat(scale * 4), dy: CGFloat(scale * 4)))
        guard let image = surface.makeImage() else { throw Issue.processing }
        return try EncodedImage(image: image, format: .png)
    }
}
