import Foundation

/// Neutralises yellowed paper by finding the page's paper colour and scaling
/// each channel so that colour becomes a clean, light grey.
enum WhiteBalance {
    struct Gains: Equatable, Sendable {
        var red = 1.0, green = 1.0, blue = 1.0
        var isNeutral: Bool { self == Gains() }
    }

    /// - Parameter rgba: tightly packed 8-bit RGBA pixels of a small copy of the page.
    static func gains(rgba: [UInt8]) -> Gains {
        var histograms = [[Int]](repeating: [Int](repeating: 0, count: 256), count: 3)
        var bright = 0
        for i in stride(from: 0, to: rgba.count - 3, by: 4) {
            let r = Int(rgba[i]), g = Int(rgba[i + 1]), b = Int(rgba[i + 2])
            // Paper is light and only mildly tinted; skip ink and saturated art.
            guard max(r, g, b) > 150, max(r, g, b) - min(r, g, b) < 90 else { continue }
            bright += 1
            histograms[0][r] += 1
            histograms[1][g] += 1
            histograms[2][b] += 1
        }
        let total = rgba.count / 4
        // Too little paper visible (a night scene, a painted cover): leave it alone.
        guard total > 0, Double(bright) / Double(total) > 0.04 else { return Gains() }

        let paper = histograms.map { percentile($0, count: bright, 0.90) }
        let target = 250.0
        func gain(_ value: Int) -> Double { min(1.6, max(1.0, target / Double(max(1, value)))) }
        return Gains(red: gain(paper[0]), green: gain(paper[1]), blue: gain(paper[2]))
    }

    private static func percentile(_ histogram: [Int], count: Int, _ fraction: Double) -> Int {
        let wanted = Int(Double(count) * fraction)
        var seen = 0
        for (value, amount) in histogram.enumerated() {
            seen += amount
            if seen > wanted { return value }
        }
        return 255
    }
}
