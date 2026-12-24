import Foundation

/// Reads an image's size from its first bytes, without decoding it.
enum ImageSize {
    static func read(_ data: Data) -> (width: Int, height: Int)? {
        let b = [UInt8](data)
        guard b.count > 30 else { return nil }
        if b[0] == 0xFF, b[1] == 0xD8 { return jpeg(b) }
        if b[0] == 0x89, b[1] == 0x50 { return (be32(b, 16), be32(b, 20)) }                  // PNG
        if b[0] == 0x47, b[1] == 0x49 { return (le16(b, 6), le16(b, 8)) }                    // GIF
        if Array(b[0..<4]) == Array("RIFF".utf8), Array(b[8..<12]) == Array("WEBP".utf8) { return webp(b) }
        return nil
    }

    private static func jpeg(_ b: [UInt8]) -> (width: Int, height: Int)? {
        var i = 2
        while i + 9 < b.count {
            guard b[i] == 0xFF else { return nil }
            let marker = b[i + 1]
            if marker == 0xFF { i += 1; continue }                  // padding
            if marker == 0x01 || (0xD0...0xD8).contains(marker) { i += 2; continue }
            // Start-of-frame markers hold the size; C4, C8 and CC are other things.
            if (0xC0...0xCF).contains(marker), marker != 0xC4, marker != 0xC8, marker != 0xCC {
                return (be16(b, i + 7), be16(b, i + 5))
            }
            i += 2 + be16(b, i + 2)
        }
        return nil
    }

    private static func webp(_ b: [UInt8]) -> (width: Int, height: Int)? {
        switch String(decoding: b[12..<16], as: UTF8.self) {
        case "VP8 ": return (le16(b, 26) & 0x3FFF, le16(b, 28) & 0x3FFF)
        case "VP8L":
            let bits = le16(b, 21) | le16(b, 23) << 16
            return ((bits & 0x3FFF) + 1, ((bits >> 14) & 0x3FFF) + 1)
        case "VP8X": return ((le16(b, 24) | Int(b[26]) << 16) + 1, (le16(b, 27) | Int(b[29]) << 16) + 1)
        default: return nil
        }
    }

    private static func be16(_ b: [UInt8], _ i: Int) -> Int { Int(b[i]) << 8 | Int(b[i + 1]) }
    private static func be32(_ b: [UInt8], _ i: Int) -> Int { be16(b, i) << 16 | be16(b, i + 2) }
    private static func le16(_ b: [UInt8], _ i: Int) -> Int { Int(b[i]) | Int(b[i + 1]) << 8 }
}
