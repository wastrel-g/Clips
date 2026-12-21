import CoreGraphics
import Foundation

/// Small VP8L writer for systems without an ImageIO WebP destination.
/// RFC 9649, sections 3 and 4. One prefix group, no predictor or color cache.
/// Literal channels and distance-one runs only. No external codec or helper.
enum LosslessWebP {
    private struct Writer {
        var bytes = [UInt8]()
        private var accumulator: UInt64 = 0
        private var n = 0

        @inline(__always) mutating func put(_ value: Int, _ count: Int) {
            accumulator |= UInt64(value) << n
            n += count
            while n >= 8 {
                bytes.append(UInt8(truncatingIfNeeded: accumulator))
                accumulator >>= 8
                n -= 8
            }
        }
        mutating func align() { if n != 0 { put(0, 8 - n) } }
        mutating func constant(_ symbol: Int) {
            put(5, 3)  // simple code, one symbol, 8-bit value
            put(symbol, 8)
        }
        mutating func tree(green: Bool = false) {
            put(0, 1)
            put(9, 4)  // read 13 code length codes, ending with 8 and 9
            put(0, 33)
            put(1, 3)
            put(1, 3)
            put(0, 1)
            // A complete tree: 232/256 + 48/512 = 1 for green + LZ lengths.
            for _ in 0..<(green ? 232 : 256) { put(0, 1) }
            if green { for _ in 0..<48 { put(1, 1) } }
        }
        @inline(__always) mutating func green(_ symbol: Int) {
            if symbol < 232 {
                put(reverse[symbol], 8)
            } else {
                let code = symbol + 232
                put(reverse[code >> 1] | ((code & 1) << 8), 9)
            }
        }
        mutating func repeatLast(_ count: Int) {
            let v = count - 1
            if v < 4 {
                green(256 + v)
                return
            }
            let bit = Int.bitWidth - v.leadingZeroBitCount - 1
            let extra = bit - 1
            green(256 + bit * 2 + ((v >> extra) & 1))
            put(v & ((1 << extra) - 1), extra)
            // Singleton distance tree uses no bits.
        }
    }

    private static let reverse: [Int] = (0..<256).map { v in
        var result = 0
        for bit in 0..<8 { result = result * 2 + ((v >> bit) & 1) }
        return result
    }

    static func encode(_ image: CGImage) throws -> Data {
        let w = image.width
        let h = image.height
        guard w > 0, h > 0, w <= 16384, h <= 16384, w * h <= 12_000_000,
            let space = CGColorSpace(name: CGColorSpace.sRGB),
            let canvas = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
        else { throw Issue.tooLarge }
        canvas.setBlendMode(.copy)
        canvas.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let memory = canvas.data else { throw Issue.read }
        return try withExtendedLifetime(canvas) {
            let rgba = memory.assumingMemoryBound(to: UInt8.self)
            let pixels = memory.assumingMemoryBound(to: UInt32.self)
            let count = w * h
            var alpha = false
            for i in 0..<count where rgba[4 * i + 3] != 255 {
                alpha = true
                break
            }
            var bits = Writer()
            bits.bytes.reserveCapacity(min(4 * mebibyte, count * 3 + 256))
            bits.put(0x2f, 8)
            bits.put(w - 1, 14)
            bits.put(h - 1, 14)
            bits.put(alpha ? 1 : 0, 1)
            bits.put(0, 6)  // version 0, no transform, no cache, no meta prefix
            bits.tree(green: true)
            bits.tree()
            bits.tree()
            if alpha { bits.tree() } else { bits.constant(255) }
            bits.constant(1)  // distance code 2, one pixel to the left
            var i = 0
            while i < count {
                if i & 0x3fff == 0 { try Task.checkCancellation() }
                let pixel = pixels[i]
                let a = Int(rgba[4 * i + 3])
                @inline(__always) func channel(_ offset: Int) -> Int {
                    let v = Int(rgba[4 * i + offset])
                    if a == 255 { return v }
                    if a == 0 { return 0 }
                    return min(255, (v * 255 + a / 2) / a)
                }
                bits.green(channel(1))
                bits.put(reverse[channel(0)], 8)
                bits.put(reverse[channel(2)], 8)
                if alpha { bits.put(reverse[a], 8) }
                i += 1
                while i < count && pixels[i] == pixel {
                    let start = i
                    let end = min(i + 4096, count)
                    repeat { i += 1 } while i < end && pixels[i] == pixel
                    bits.repeatLast(i - start)
                }
            }
            bits.align()
            let size = bits.bytes.count
            let pad = size & 1
            var file = Data(capacity: 20 + size + pad)
            func word(_ n: Int) {
                withUnsafeBytes(of: UInt32(n).littleEndian) { file.append(contentsOf: $0) }
            }
            file.append(contentsOf: "RIFF".utf8)
            word(size + 12 + pad)
            file.append(contentsOf: "WEBPVP8L".utf8)
            word(size)
            file.append(contentsOf: bits.bytes)
            if pad == 1 { file.append(0) }
            return file
        }
    }
}
