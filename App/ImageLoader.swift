import CoreImage
import ImageIO
import UIKit

/// Turns pages and covers into ready-to-draw images, off the main thread.
actor ImageLoader {
    struct UnreadableImage: LocalizedError {
        var errorDescription: String? { "This page's image is damaged or in a format iPadOS can't show." }
    }

    private let client: KomgaClient?
    private let store: PageStore
    private let memory = NSCache<NSString, UIImage>()
    private var running: [String: Task<UIImage, Error>] = [:]
    /// Works in plain sRGB so the white balance gains, measured on sRGB pixels, fit.
    private static let context = CIContext(options: [
        .cacheIntermediates: false,
        .workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB) as Any,
    ])

    init(client: KomgaClient?, store: PageStore) {
        self.client = client
        self.store = store
        memory.totalCostLimit = 350_000_000
    }

    func cover(_ item: ThumbnailItem) async throws -> UIImage {
        let client = self.client, store = self.store
        return try await image(key: item.cacheKey) {
            if case .book(let id, _) = item, let saved = await store.downloadedPage(book: id, page: 0) {
                return try Self.decode(saved, longest: 900)
            }
            let data = try await Self.data(key: item.cacheKey, store: store) {
                guard let client else { throw KomgaError.unreachable }
                return try await client.thumbnail(item)
            }
            return try Self.decode(data, longest: 900)
        }
    }

    func page(book: Book, number: Int, adjustments: Adjustments) async throws -> UIImage {
        let client = self.client, store = self.store
        let key = "page-\(book.id)-\(book.lastModified ?? "")-\(number)"
        return try await image(key: "\(key)-\(adjustments.hashValue)") {
            let data: Data
            if let saved = await store.downloadedPage(book: book.id, page: number) {
                data = saved
            } else {
                data = try await Self.data(key: key, store: store) {
                    guard let client else { throw KomgaError.unreachable }
                    return try await client.pageImage(book: book.id, page: number)
                }
            }
            return Self.adjust(try Self.decode(data, longest: 3400), adjustments)
        }
    }

    // MARK: Steps

    /// Shares one task between a prefetch and the page that then needs it.
    private func image(key: String, make: @escaping @Sendable () async throws -> UIImage) async throws -> UIImage {
        if let ready = memory.object(forKey: key as NSString) { return ready }
        if let task = running[key] { return try await task.value }
        let task = Task.detached(priority: .userInitiated, operation: make)
        running[key] = task
        defer { running[key] = nil }
        let image = try await task.value
        let cost = Int(image.size.width * image.scale * image.size.height * image.scale * 4)
        memory.setObject(image, forKey: key as NSString, cost: cost)
        return image
    }

    private static func data(key: String, store: PageStore, fetch: () async throws -> Data) async throws -> Data {
        if let saved = await store.cached(key) { return saved }
        let data = try await fetch()
        await store.cache(data, key: key)
        return data
    }

    private static func decode(_ data: Data, longest: Int) throws -> UIImage {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options) else { throw UnreadableImage() }
        var limit = longest
        // Webtoon strips are very tall; a normal limit would make them blurry.
        if let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = info[kCGImagePropertyPixelWidth] as? Double,
           let height = info[kCGImagePropertyPixelHeight] as? Double, width > 0, height / width > 2.5 {
            limit = 12_000
        }
        let thumbnail: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: limit,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnail as CFDictionary) else {
            throw UnreadableImage()
        }
        return UIImage(cgImage: image)
    }

    private static func adjust(_ image: UIImage, _ adjustments: Adjustments) -> UIImage {
        guard !adjustments.isNeutral, let original = image.cgImage else { return image }
        var result = CIImage(cgImage: original)
        if adjustments.whiteBalance {
            let gains = WhiteBalance.gains(rgba: sample(original))
            if !gains.isNeutral {
                result = result.applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: gains.red, y: 0, z: 0, w: 0),
                    "inputGVector": CIVector(x: 0, y: gains.green, z: 0, w: 0),
                    "inputBVector": CIVector(x: 0, y: 0, z: gains.blue, w: 0),
                ])
            }
        }
        if adjustments.brightness != 0 || adjustments.contrast != 1 {
            result = result.applyingFilter("CIColorControls", parameters: [
                kCIInputBrightnessKey: adjustments.brightness,
                kCIInputContrastKey: adjustments.contrast,
            ])
        }
        let space = CGColorSpace(name: CGColorSpace.sRGB)
        guard let output = context.createCGImage(result, from: result.extent, format: .RGBA8, colorSpace: space) else {
            return image
        }
        return UIImage(cgImage: output)
    }

    /// A 128-pixel-wide copy is plenty to find the paper colour.
    private static func sample(_ image: CGImage) -> [UInt8] {
        let width = 128
        let height = max(1, min(512, image.height * width / max(1, image.width)))
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { buffer in
            let canvas = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                   bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            canvas?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return pixels
    }
}
