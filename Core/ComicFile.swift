import Foundation
#if canImport(CArchive)
import CArchive
#endif
#if canImport(UIKit)
import UIKit
#endif

enum ComicFileError: LocalizedError, Equatable {
    case missing
    case unreadable(String?)
    case empty

    var errorDescription: String? {
        switch self {
        case .missing: return "This file is no longer there. It may have been moved or deleted, or its folder may need linking again."
        case .unreadable(let reason):
            let reason = reason ?? ""
            if reason.contains("solid") {
                return "This CBR uses an old \"solid\" format that iPadOS can't unpack. Save it as a CBZ, or read it through Komga."
            }
            if reason.contains("ncrypt") { return "This file is password-protected, so it can't be opened." }
            return "This file couldn't be opened. It may be damaged." + (reason.isEmpty ? "" : "\n(\(reason))")
        case .empty: return "There are no page images in this file."
        }
    }
}

/// Where a page sits inside its file, and its size when known.
struct IndexedPage: Codable, Hashable, Sendable {
    let entry: Int
    var width: Int?
    var height: Int?
}

/// One open comic file. Archives are read front to back, so the reader stays
/// open between pages; only going backwards starts over.
actor ComicFile {
    static let extensions: Set<String> = ["cbz", "cbr", "cb7", "cbt", "zip", "rar", "7z", "pdf"]
    private static let images: Set<String> = ["jpg", "jpeg", "png", "webp", "gif", "avif", "heic", "jxl", "bmp", "tif", "tiff"]

    private let url: URL
    private var archive: Archive?
    /// For ZIP files, where each page is, so any of them can be read directly.
    private var places: [Int: RemotePage]?
    private var isPDF: Bool { url.pathExtension.lowercased() == "pdf" }

    init(url: URL) { self.url = url }

    /// Lists the pages in reading order.
    func index() throws -> [IndexedPage] {
        if isPDF { return try pdfIndex() }
        let archive = try reopen()
        var found: [(name: String, page: IndexedPage)] = []
        while let name = try archive.next() {
            guard Self.isPage(name) else { continue }
            let size = archive.imageSize()
            found.append((name, IndexedPage(entry: archive.position, width: size?.width, height: size?.height)))
        }
        self.archive = nil
        guard !found.isEmpty else { throw ComicFileError.empty }
        return found.sorted { Self.comesFirst($0.name, $1.name) }.map(\.page)
    }

    /// The names of the pages, in no particular order.
    func names() -> [String] {
        guard !isPDF, let archive = try? Archive(path: url.path) else { return [] }
        var found: [String] = []
        while let name = try? archive.next() { if Self.isPage(name) { found.append(name) } }
        return found
    }

    /// - Parameter longest: how large to draw PDF pages, in pixels.
    func data(for page: IndexedPage, longest: Int = 2600) async throws -> Data {
        if isPDF { return try pdfPage(page.entry, longest: CGFloat(longest)) }
        if let place = await zipPlaces()[page.entry], let data = try? await directZip.data(for: place) { return data }
        return try unpack(page)
    }

    /// Whether any page can be read without going through the ones before it.
    func opensAnywhere() async -> Bool {
        if isPDF { return true }
        return await !zipPlaces().isEmpty
    }

    private var directZip: RemoteZip {
        let url = self.url
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        return RemoteZip(size: size) { range in
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            try file.seek(toOffset: UInt64(range.lowerBound))
            return try file.read(upToCount: Int(range.upperBound - range.lowerBound)) ?? Data()
        }
    }

    /// Matches the archive's own numbering to places in the file, by name.
    /// Empty for anything that isn't a plain ZIP.
    private func zipPlaces() async -> [Int: RemotePage] {
        if let places { return places }
        var found: [Int: RemotePage] = [:]
        if let list = try? await directZip.list(), let names = try? Archive(path: url.path) {
            let byName = Dictionary(list.map { ($0.name, $0.page) }, uniquingKeysWith: { a, _ in a })
            // Two entries with one name can't be told apart; leave those alone.
            let repeated = Set(Dictionary(grouping: list, by: \.name).filter { $0.value.count > 1 }.keys)
            while let name = try? names.next() {
                if !repeated.contains(name), let page = byName[name] { found[names.position] = page }
            }
        }
        places = found
        return found
    }

    private func unpack(_ page: IndexedPage) throws -> Data {
        var archive = try self.archive ?? reopen()
        if archive.position >= page.entry { archive = try reopen() }
        do {
            while archive.position < page.entry {
                guard try archive.next() != nil else { throw ComicFileError.missing }
            }
            return try archive.contents()
        } catch {
            self.archive = nil
            throw error
        }
    }

    private func reopen() throws -> Archive {
        archive = nil
        guard FileManager.default.fileExists(atPath: url.path) else { throw ComicFileError.missing }
        let opened = try Self.coordinated(url) { try Archive(path: $0.path) }
        archive = opened
        return opened
    }

    /// Lets iCloud Drive and similar fetch a file that isn't on the iPad yet.
    private static func coordinated<T>(_ url: URL, _ body: (URL) throws -> T) throws -> T {
        #if os(Linux)
        return try body(url)
        #else
        var failure: NSError?
        var result: Result<T, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &failure) { ready in
            result = Result { try body(ready) }
        }
        if let failure { throw failure }
        guard let result else { throw ComicFileError.missing }
        return try result.get()
        #endif
    }

    static func isPage(_ name: String) -> Bool {
        let parts = name.split(separator: "/")
        guard let last = parts.last, !last.hasPrefix("."), !parts.contains("__MACOSX") else { return false }
        return images.contains((String(last) as NSString).pathExtension.lowercased())
    }

    /// Numbers in order (2 before 10), folder by folder.
    static func comesFirst(_ a: String, _ b: String) -> Bool {
        let a = a.split(separator: "/"), b = b.split(separator: "/")
        for (x, y) in zip(a, b) where x != y {
            switch String(x).compare(String(y), options: [.numeric, .caseInsensitive]) {
            case .orderedAscending: return true
            case .orderedDescending: return false
            case .orderedSame: return x < y
            }
        }
        return a.count < b.count
    }

    // MARK: PDF

    #if canImport(UIKit)
    private func pdf() throws -> CGPDFDocument {
        guard FileManager.default.fileExists(atPath: url.path) else { throw ComicFileError.missing }
        let document = try Self.coordinated(url) { CGPDFDocument($0 as CFURL) }
        guard let document, document.isUnlocked else { throw ComicFileError.unreadable(nil) }
        return document
    }

    private static func size(of page: CGPDFPage) -> CGSize {
        let box = page.getBoxRect(.cropBox)
        return page.rotationAngle % 180 == 0 ? box.size : CGSize(width: box.height, height: box.width)
    }

    private func pdfIndex() throws -> [IndexedPage] {
        let document = try pdf()
        guard document.numberOfPages > 0 else { throw ComicFileError.empty }
        return (1...document.numberOfPages).map { number in
            let size = document.page(at: number).map(Self.size(of:))
            return IndexedPage(entry: number, width: size.map { Int($0.width) }, height: size.map { Int($0.height) })
        }
    }

    private func pdfPage(_ number: Int, longest: CGFloat) throws -> Data {
        guard let page = try pdf().page(at: number) else { throw ComicFileError.missing }
        let size = Self.size(of: page)
        guard size.width > 0, size.height > 0 else { throw ComicFileError.unreadable(nil) }
        let scale = longest / max(size.width, size.height)
        let target = CGSize(width: size.width * scale, height: size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: target, format: format).jpegData(withCompressionQuality: 0.92) { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: target))
            let canvas = context.cgContext
            canvas.translateBy(x: 0, y: target.height)
            canvas.scaleBy(x: scale, y: -scale)
            canvas.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size), rotate: 0, preserveAspectRatio: true))
            canvas.drawPDFPage(page)
        }
    }
    #else
    private func pdfIndex() throws -> [IndexedPage] { throw ComicFileError.unreadable(nil) }
    private func pdfPage(_ number: Int, longest: CGFloat) throws -> Data { throw ComicFileError.unreadable(nil) }
    #endif
}

/// A forward-only reader over ZIP, RAR, 7z and TAR files.
private final class Archive {
    private let handle: OpaquePointer
    /// Number of the current entry, starting at 0.
    private(set) var position = -1

    /// Without this, libarchive can't return names with accents or in Japanese,
    /// and their pages end up in the wrong order.
    private static let usesUTF8: Bool = {
        let names: [String] = ["UTF-8", "en_US.UTF-8", "C.UTF-8"]
        return names.contains { setlocale(LC_CTYPE, $0) != nil }
    }()

    init(path: String) throws {
        _ = Self.usesUTF8
        guard let handle = archive_read_new() else { throw ComicFileError.unreadable(nil) }
        self.handle = handle
        archive_read_support_filter_all(handle)
        archive_read_support_format_all(handle)
        if archive_read_open_filename(handle, path, 1 << 18) != 0 { throw failure() }
    }

    deinit { archive_read_free(handle) }

    private func failure() -> ComicFileError {
        .unreadable(archive_error_string(handle).map { String(cString: $0) })
    }

    /// Moves to the next entry and returns its name, or nil at the end.
    func next() throws -> String? {
        var entry: OpaquePointer?
        let status = archive_read_next_header(handle, &entry)
        if status == 1 { return nil }                               // end of file
        guard status >= -20, let entry else { throw failure() }     // warnings are fine
        position += 1
        guard archive_entry_filetype(entry) & 0o170000 == 0o100000 else { return "" }
        guard let name = archive_entry_pathname_utf8(entry) ?? archive_entry_pathname(entry) else { return "page.jpg" }
        return String(cString: name).replacingOccurrences(of: "\\", with: "/")
    }

    func contents() throws -> Data {
        var result = Data()
        try read(limit: 300_000_000) { result.append($0); return false }
        guard !result.isEmpty else { throw failure() }
        return result
    }

    /// Reads only as much of the entry as it takes to find the size.
    func imageSize() -> (width: Int, height: Int)? {
        var start = Data()
        var size: (width: Int, height: Int)?
        try? read(limit: 1 << 19) { part in
            start.append(part)
            size = ImageSize.read(start)
            return size != nil
        }
        return size
    }

    private func read(limit: Int, _ use: (Data) -> Bool) throws {
        var buffer = [UInt8](repeating: 0, count: 1 << 16)
        var total = 0
        while total < limit {
            let count = archive_read_data(handle, &buffer, buffer.count)
            if count == 0 { return }
            guard count > 0 else { throw failure() }
            total += count
            if use(Data(buffer[0..<count])) { return }
        }
    }
}
