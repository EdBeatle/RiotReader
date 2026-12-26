import Foundation

/// Page and cover files on disk: a cache that trims itself, and downloads that
/// stay until deleted.
actor PageStore {
    struct Download: Codable, Identifiable, Sendable {
        var book: Book
        var pages: [BookPage]
        var completed: Bool
        var id: String { book.id }
    }

    private let cache: URL
    private let downloads: URL
    private let cacheLimit: Int64
    private var writtenSinceTrim: Int64 = 0

    init(cache: URL, downloads: URL, cacheLimit: Int64 = 1_500_000_000) {
        self.cache = cache
        self.downloads = downloads
        self.cacheLimit = cacheLimit
        for folder in [cache, downloads] {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }

    // MARK: Cache

    func cached(_ key: String) -> Data? {
        let file = cache.appendingPathComponent(Self.safe(key))
        guard let data = try? Data(contentsOf: file) else { return nil }
        // The modification date doubles as "last used" for trimming.
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        return data
    }

    func isCached(_ key: String) -> Bool {
        FileManager.default.fileExists(atPath: cache.appendingPathComponent(Self.safe(key)).path)
    }

    func cache(_ data: Data, key: String) {
        try? data.write(to: cache.appendingPathComponent(Self.safe(key)), options: .atomic)
        writtenSinceTrim += Int64(data.count)
        if writtenSinceTrim > cacheLimit / 10 { trimCache() }
    }

    func trimCache() {
        writtenSinceTrim = 0
        var files = cacheFiles()
        var total = files.reduce(0) { $0 + $1.size }
        guard total > cacheLimit else { return }
        files.sort { $0.used < $1.used }
        for file in files where total > cacheLimit * 8 / 10 {
            try? FileManager.default.removeItem(at: file.url)
            total -= file.size
        }
    }

    func clearCache() { cacheFiles().forEach { try? FileManager.default.removeItem(at: $0.url) } }
    func cacheSize() -> Int64 { cacheFiles().reduce(0) { $0 + $1.size } }

    private func cacheFiles() -> [(url: URL, size: Int64, used: Date)] {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: cache, includingPropertiesForKeys: Array(keys))) ?? []
        return files.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
            return (url, Int64(values.fileSize ?? 0), values.contentModificationDate ?? .distantPast)
        }
    }

    // MARK: Downloads

    func allDownloads() -> [Download] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: downloads, includingPropertiesForKeys: nil)) ?? []
        func sortKey(_ item: Download) -> String { "\(item.book.seriesTitle ?? "") \(item.book.title)" }
        return folders.compactMap { read($0) }.sorted {
            sortKey($0).compare(sortKey($1), options: [.numeric, .caseInsensitive]) == .orderedAscending
        }
    }

    func download(_ book: String) -> Download? { read(folder(book)) }

    /// Bytes on disk for each download.
    func downloadSizes() -> [String: Int64] {
        var sizes: [String: Int64] = [:]
        for item in allDownloads() {
            let files = (try? FileManager.default.contentsOfDirectory(at: folder(item.id), includingPropertiesForKeys: [.fileSizeKey])) ?? []
            sizes[item.id] = files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
        }
        return sizes
    }

    func save(_ download: Download) throws {
        try FileManager.default.createDirectory(at: folder(download.id), withIntermediateDirectories: true)
        try JSONEncoder().encode(download).write(to: folder(download.id).appendingPathComponent("book.json"), options: .atomic)
    }

    /// Keeps a download's own bookmark current, for the next time it is opened offline.
    func setProgress(book: String, page: Int, completed: Bool) {
        guard var saved = download(book) else { return }
        saved.book.readProgress = ReadProgress(page: page, completed: completed, lastModified: nil)
        try? save(saved)
    }

    func setRead(book: String, read: Bool) {
        guard var saved = download(book) else { return }
        saved.book.readProgress = read
            ? ReadProgress(page: saved.book.media.pagesCount, completed: true, lastModified: nil) : nil
        try? save(saved)
    }

    func hasPage(book: String, page: Int) -> Bool {
        FileManager.default.fileExists(atPath: pageFile(book, page).path)
    }

    func savePage(_ data: Data, book: String, page: Int) throws {
        // Fails if the download was deleted meanwhile, which stops the task.
        try data.write(to: pageFile(book, page), options: .atomic)
    }

    func downloadedPage(book: String, page: Int) -> Data? { try? Data(contentsOf: pageFile(book, page)) }
    func deleteDownload(_ book: String) { try? FileManager.default.removeItem(at: folder(book)) }

    private func folder(_ book: String) -> URL { downloads.appendingPathComponent(Self.safe(book), isDirectory: true) }
    private func pageFile(_ book: String, _ page: Int) -> URL { folder(book).appendingPathComponent("\(page).img") }

    private func read(_ folder: URL) -> Download? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("book.json")) else { return nil }
        return try? JSONDecoder().decode(Download.self, from: data)
    }

    private static func safe(_ key: String) -> String {
        String(key.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_" })
    }
}
