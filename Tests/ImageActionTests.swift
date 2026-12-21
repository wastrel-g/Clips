import AppKit
import ImageIO

func fixtureImage(w: Int, h: Int, alpha: Bool) throws -> CGImage {
    var pixels = [UInt8]()
    for row in 0..<h {
        for col in 0..<w {
            if row % 3 == 2 {
                pixels += [21, 233, 255, 255]
                continue
            }
            let a = alpha && col % 3 == 0 ? 85 : 255
            pixels += [UInt8(col % (a + 1)), UInt8((col + row) % (a + 1)), UInt8(row % (a + 1)), UInt8(a)]
        }
    }
    let provider = try unwrap(CGDataProvider(data: Data(pixels) as CFData))
    return try unwrap(
        CGImage(
            width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
}

func rgbaPixels(_ image: CGImage) throws -> Data {
    let c = try unwrap(
        CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    c.setBlendMode(.copy)
    c.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return Data(bytes: try unwrap(c.data), count: image.width * image.height * 4)
}

@MainActor
func checkImageActions() throws {
    for string in ["https://example.org/a?x=3#t", "Привет, мир! Київ, 日本語 👋"] {
        let qr = try LocalQR.generate(string)
        try expect(try CopyAction.qr(0).values(qr.payload, prefs: Preferences()) == [string], "generated QR round trip")
        try expect(qr.bytes.starts(with: [137, 80, 78, 71]) && qr.width == qr.height, "PNG code")
    }
    try mustFail("too much QR input") { _ = try LocalQR.generate(String(repeating: "я", count: LocalQR.maxBytes)) }
    for (width, alpha) in [(1, false), (2, true), (17, false), (256, true), (4107, false)] {
        let image = try fixtureImage(w: width, h: 12, alpha: alpha)
        let bytes = try LosslessWebP.encode(image)
        try expect(bytes.starts(with: "RIFF".utf8) && bytes[8..<16].elementsEqual("WEBPVP8L".utf8), "VP8L container")
        let src = try unwrap(CGImageSourceCreateWithData(bytes as CFData, nil))
        let decoded = try unwrap(CGImageSourceCreateImageAtIndex(src, 0, nil))
        try expect(
            try image.width == decoded.width && image.height == decoded.height
                && rgbaPixels(image) == rgbaPixels(decoded), "WebP exact pixels including alpha and long runs")
    }
    let input = try fixtureImage(w: 256, h: 128, alpha: true)
    let png = try ImageFormat.png.encode(input)
    for format in ImageFormat.allCases {
        let result = try ImageRecipe(format: format, edge: 128).apply(png)
        try expect(
            result.width == 128 && result.height == 64 && result.bytes.count > 30, "bounded conversion \(format)")
        let label = try unwrap(result.description.components(separatedBy: "·").last).trimmingCharacters(
            in: .whitespaces)
        try expect(
            label == formatBytes(result.bytes.count) && Int(label.filter { $0.isNumber }) == result.bytes.count,
            "actual byte count in the localized label")
    }
    let rotated = NSMutableData()
    let dest = try unwrap(CGImageDestinationCreateWithData(rotated, ImageFormat.jpeg.type as CFString, 1, nil))
    CGImageDestinationAddImage(dest, input, [kCGImagePropertyOrientation: 6] as CFDictionary)
    try expect(CGImageDestinationFinalize(dest), "test EXIF")
    let converted = try ImageRecipe(edge: 100).apply(rotated as Data)
    try expect(converted.width == 50 && converted.height == 100, "apply orientation once")
    try mustFail("invalid size") { _ = try ImageRecipe(edge: 0).apply(png) }
    try mustFail("bad image") { _ = try ImageRecipe().apply(Data([1])) }
}
