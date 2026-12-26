import ImageIO
import UIKit

/// Turns pages and covers into ready-to-draw images, off the main thread.
actor ImageLoader {
    struct UnreadableImage: LocalizedError {
        var errorDescription: String? { "This page's image is damaged or in a format iPadOS can't show." }
    }

    private let client: KomgaClient?
    private let store: PageStore
    private let local: LocalLibrary
    private let memory = NSCache<NSString, UIImage>()
    /// Previews have their own space, so they never push out the pages.
    private let small = NSCache<NSString, UIImage>()
    private var running: [String: Task<UIImage, Error>] = [:]
    init(client: KomgaClient?, store: PageStore, local: LocalLibrary) {
        self.client = client
        self.store = store
        self.local = local
        memory.totalCostLimit = 350_000_000
        small.countLimit = 150
    }

    func cover(_ item: ThumbnailItem) async throws -> UIImage {
        let client = self.client, store = self.store, local = self.local
        return try await image(key: item.cacheKey) {
            if let (book, page) = item.localPage {
                if let saved = await store.cached(item.cacheKey) { return try Self.decode(saved, longest: 900) }
                let image = try Self.decode(try await local.pageData(book, number: page), longest: 700)
                // Keep a small copy: opening the comic again for its cover is slow.
                if let small = image.jpegData(compressionQuality: 0.85) { await store.cache(small, key: item.cacheKey) }
                return image
            }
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

    func page(book: Book, number: Int) async throws -> UIImage {
        try await image(key: Self.key(book, number)) { [self] in
            try Self.decode(try await original(book: book, number: number), longest: 3400)
        }
    }

    /// Full resolution, for saving. Not kept in memory.
    func fullPage(book: Book, number: Int) async throws -> UIImage {
        try Self.decode(try await original(book: book, number: number), longest: 9000)
    }

    /// The page as Photos can store it: untouched if it is a JPEG or PNG.
    func photoData(book: Book, number: Int) async throws -> Data? {
        let data = try await original(book: book, number: number)
        if data.starts(with: [0xFF, 0xD8]) || data.starts(with: [0x89, 0x50]) { return data }
        return try Self.decode(data, longest: 9000).jpegData(compressionQuality: 0.95)
    }

    private static func key(_ book: Book, _ number: Int) -> String { "page-\(book.id)-\(book.lastModified ?? "")-\(number)" }

    private func original(book: Book, number: Int) async throws -> Data {
        if book.isLocal {
            // Pages from the cloud are kept, so they are only fetched once.
            guard await local.isInCloud(book.id) else { return try await local.pageData(book.id, number: number) }
            let local = self.local
            return try await Self.data(key: Self.key(book, number), store: store) {
                try await local.pageData(book.id, number: number)
            }
        }
        if let saved = await store.downloadedPage(book: book.id, page: number) { return saved }
        let client = self.client
        return try await Self.data(key: Self.key(book, number), store: store) {
            guard let client else { throw KomgaError.unreachable }
            return try await client.pageImage(book: book.id, page: number)
        }
    }

    /// A cover from the web, for the release calendar. Tiny images are
    /// placeholders that some sites send when they have no cover.
    func web(_ url: URL) async throws -> UIImage {
        let store = self.store
        return try await image(key: "web-\(url.absoluteString)") {
            let data = try await Self.data(key: "web-\(url.absoluteString)", store: store) {
                let (data, response) = try await URLSession.shared.data(from: url)
                guard (response as? HTTPURLResponse)?.statusCode == 200, data.count > 1500 else { throw UnreadableImage() }
                return data
            }
            return try Self.decode(data, longest: 300)
        }
    }

    // MARK: Previews

    private static let previewSize = 520

    private static func previewKey(_ book: Book, _ number: Int) -> String { "t-\(book.id)-\(book.lastModified ?? "")-\(number)" }

    /// A small picture of a page for the strip, or nil if it can't be had.
    func preview(book: Book, number: Int) async -> UIImage? {
        let key = Self.previewKey(book, number)
        if let ready = small.object(forKey: key as NSString) { return ready }
        var image: UIImage?
        if let saved = await store.cached(key) {
            image = try? await Self.shrink(saved)
        } else {
            // Pages that only rush past while dragging aren't worth making.
            try? await Task.sleep(nanoseconds: 70_000_000)
            if Task.isCancelled { return nil }
            image = try? await makePreview(book, number, for: .strip)
        }
        if let image { small.setObject(image, forKey: key as NSString) }
        return image
    }

    /// Fills the strip in the background, two pages at a time.
    func preparePreviews(book: Book, around page: Int, count: Int, whole: Bool) async {
        // Every page of a cloud comic would have to be downloaded in full.
        if book.isLocal, await local.isInCloud(book.id) { return }
        var numbers = Array(1...max(1, count)), width = 2
        if book.isLocal, await !local.opensAnywhere(book.id) {
            width = 1                       // unpacked front to back, in one go
        } else {
            numbers.sort { (abs($0 - page), $0) < (abs($1 - page), $1) }
            if !whole, !book.isLocal, await store.download(book.id)?.completed != true { numbers = Array(numbers.prefix(50)) }
        }
        for start in stride(from: 0, to: numbers.count, by: width) {
            if Task.isCancelled { return }
            await withTaskGroup(of: Void.self) { group in
                for number in numbers[start..<min(start + width, numbers.count)] {
                    group.addTask {
                        guard await !self.store.isCached(Self.previewKey(book, number)) else { return }
                        _ = try? await self.makePreview(book, number, for: .filling)
                    }
                }
            }
        }
    }

    private func makePreview(_ book: Book, _ number: Int, for use: LocalLibrary.Use) async throws -> UIImage {
        let key = Self.previewKey(book, number), data: Data
        if book.isLocal {
            data = await local.isInCloud(book.id)
                ? try await original(book: book, number: number)
                : try await local.pageData(book.id, number: number, for: use, longest: Self.previewSize)
        } else if let saved = await store.downloadedPage(book: book.id, page: number) {
            data = saved
        } else if let saved = await store.cached(Self.key(book, number)) {
            data = saved
        } else {
            guard let client else { throw KomgaError.unreachable }
            data = try await client.thumbnail(.page(book: book.id, number: number))
        }
        let image = try await Self.shrink(data)
        if let jpeg = image.jpegData(compressionQuality: 0.8) { await store.cache(jpeg, key: key) }
        return image
    }

    /// Runs outside the actor, so several can be made at the same time.
    private nonisolated static func shrink(_ data: Data) async throws -> UIImage {
        try decode(data, longest: previewSize, keepsStrips: false)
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

    private static func decode(_ data: Data, longest: Int, keepsStrips: Bool = true) throws -> UIImage {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options) else { throw UnreadableImage() }
        var limit = longest
        // Webtoon strips are very tall; a normal limit would make them blurry.
        if keepsStrips, let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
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
}
