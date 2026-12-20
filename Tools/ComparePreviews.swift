import AppKit

// The screenshots shipped with the two guides are also reviewed layout references.
// Compare in points so that the Mac used for testing does not need a Retina display.
@main
struct ComparePreviews {
    struct Frame {
        let width: Int
        let height: Int
        let pixels: [UInt8]

        init(_ url: URL) throws {
            guard let bitmap = NSBitmapImageRep(data: try Data(contentsOf: url)), let source = bitmap.cgImage else {
                throw CocoaError(.fileReadCorruptFile)
            }
            width = 270
            height = Int((Double(width) * Double(source.height) / Double(source.width)).rounded())
            guard (90...500).contains(height), source.width >= width else { throw CocoaError(.fileReadCorruptFile) }
            var buffer = [UInt8](repeating: 255, count: width * height * 4)
            let w = width
            let h = height
            try buffer.withUnsafeMutableBytes { raw in
                guard
                    let canvas = CGContext(
                        data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                else { throw CocoaError(.fileReadUnknown) }
                canvas.interpolationQuality = .high
                canvas.draw(source, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
            pixels = buffer
        }
        func compare(_ candidate: Frame, name: String) -> Bool {
            guard width == candidate.width, height == candidate.height else {
                print("Changed proportions:", name)
                return false
            }
            var changes = 0
            let count = width * height
            for i in stride(from: 0, to: pixels.count, by: 4) {
                if (i..<i + 3).contains(where: { abs(Int(pixels[$0]) - Int(candidate.pixels[$0])) > 35 }) {
                    changes += 1
                }
            }
            let difference = 100 * Double(changes) / Double(count)
            print(name, String(format: "%.2f%% changed pixels", difference))
            return difference < 1.0
        }
    }

    static func main() {
        let args = CommandLine.arguments
        guard args.count == 3 else { exit(2) }
        let docs = URL(fileURLWithPath: args[1], isDirectory: true)
        let actual = URL(fileURLWithPath: args[2], isDirectory: true)
        var names = ["installer", "installer-ru"]
        for theme in ["light", "dark"] {
            for surface in ["panel", "editor"] {
                for lang in ["", "-en"] { names.append(theme + "-" + surface + lang) }
            }
        }
        var ok = true
        for name in names {
            do {
                let reference = try Frame(docs.appendingPathComponent(name + ".png"))
                let candidate = try Frame(actual.appendingPathComponent(name + ".png"))
                if !reference.compare(candidate, name: name) { ok = false }
            } catch {
                print("Missing or unreadable preview:", name)
                ok = false
            }
        }
        guard ok else {
            print("Review the affected views in build/preview before replacing any reference in docs.")
            exit(1)
        }
    }
}
