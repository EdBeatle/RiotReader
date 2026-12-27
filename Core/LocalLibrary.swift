import Foundation

/// A folder the app reads comics from. Without a bookmark it is the app's own
/// folder of imported files.
struct LocalSource: Codable, Hashable, Identifiable, Sendable {
    let id: String
    var name: String
    var bookmark: Data?

    static let imported = LocalSource(id: "imported", name: "Imported", bookmark: nil)
    var isImported: Bool { id == Self.imported.id }
}

struct LocalComic: Hashable, Identifiable, Sendable {
    let book: Book
    let source: String
    /// Folders between the source and the file.
    let folder: [String]
    let url: URL
    var id: String { book.id }
}

/// Comics stored on the iPad. Their progress stays here, since Komga has never
/// heard of them.
actor LocalLibrary {
    private struct Saved: Codable {
        var sources: [LocalSource] = []
        var pages: [String: [IndexedPage]] = [:]
        var progress: [String: ReadProgress] = [:]
        /// Optional so that files saved by older versions still load.
        var cloud: [String: CloudComic]?
    }

    /// A comic read straight from a server.
    private struct CloudComic: Codable {
        var item: CloudItem
        var pages: [RemotePage]
    }

    private let file: URL
    private let importFolder: URL
    private var saved: Saved
    private var roots: [String: URL] = [:]
    private var found: [LocalComic] = []
    /// Comics seen while browsing the cloud. Only opened ones are saved.
    private var offered: [String: CloudItem] = [:]
    private var cloud: WebDAVClient?
    /// What a file is opened for. Each use keeps its own place in the file, so
    /// making previews doesn't slow down turning pages.
    enum Use: Sendable { case reading, strip, filling }
    private var open: [(id: String, use: Use, comic: ComicFile)] = []

    init(file: URL, importFolder: URL) {
        self.file = file
        self.importFolder = importFolder
        saved = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
        try? FileManager.default.createDirectory(at: importFolder, withIntermediateDirectories: true)
    }

    private func save() { try? JSONEncoder().encode(saved).write(to: file, options: .atomic) }

    // MARK: Sources

    var sources: [LocalSource] { saved.sources }
    /// Linked folders that can't be reached, e.g. because their app was removed.
    func unreachable() -> Set<String> { Set(saved.sources.map(\.id)).subtracting(roots.keys) }

    enum Added: Sendable { case linked, imported(Int) }

    /// Takes whatever the file picker returns: folders are read where they are,
    /// single files are copied in.
    func add(_ url: URL) throws -> Added {
        let access = Self.beginAccess(url)
        defer { if access { Self.endAccess(url) } }
        let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
        guard isFolder else {
            try importFile(url)
            return .imported(1)
        }
        // Some pickers (LiveContainer's older fix) hand over a temporary copy of
        // the folder, which will vanish. Keep those files instead of linking.
        if url.path.contains("/tmp/") || url.path.contains("-Inbox/") {
            let files = Self.files(in: url)
            for file in files {
                let folder = ([url.lastPathComponent] + file.folder).reduce(importFolder) { $0.appendingPathComponent($1) }
                try importFile(file.url, into: folder)
            }
            return .imported(files.count)
        }
        try link(folder: url)
        return .linked
    }

    private func link(folder: URL) throws {
        _ = Self.beginAccess(folder)
        let bookmark = try Self.bookmark(for: folder)
        if let known = saved.sources.firstIndex(where: { roots[$0.id]?.standardizedFileURL == folder.standardizedFileURL }) {
            saved.sources[known].bookmark = bookmark
        } else {
            let source = LocalSource(id: UUID().uuidString, name: folder.lastPathComponent, bookmark: bookmark)
            saved.sources.append(source)
            roots[source.id] = folder
        }
        save()
    }

    /// Forgets the folder. Its files are left alone.
    func unlink(_ id: String) {
        roots[id] = nil
        saved.sources.removeAll { $0.id == id }
        found.removeAll { $0.source == id }
        save()
    }

    /// Copies a file into the app. A file that is already there is left as is.
    private func importFile(_ url: URL, into folder: URL? = nil) throws {
        let folder = folder ?? importFolder
        guard ComicFile.extensions.contains(url.pathExtension.lowercased()) else { throw ComicFileError.unreadable("not a comic file") }
        let name = url.deletingPathExtension().lastPathComponent
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var target = folder.appendingPathComponent(url.lastPathComponent)
        var number = 2
        while FileManager.default.fileExists(atPath: target.path) {
            if Self.size(of: target) == Self.size(of: url) { return }
            target = folder.appendingPathComponent("\(name) \(number).\(url.pathExtension)")
            number += 1
        }
        try FileManager.default.copyItem(at: url, to: target)
    }

    /// Deletes a comic's file for good, in a linked folder too. Its progress is
    /// kept, in case the same file comes back.
    func delete(_ id: String) throws {
        guard let comic = comic(id) else { return }
        open.removeAll { $0.id == id }
        try Self.remove(comic.url)
        found.removeAll { $0.id == id }
        saved.pages[id] = nil
        save()
        guard comic.source == LocalSource.imported.id else { return }
        // Tidy up the app's own folders; linked ones are left as they are.
        var folder = comic.url.deletingLastPathComponent()
        while folder.path.hasPrefix(importFolder.path + "/"),
              (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty == true {
            try? FileManager.default.removeItem(at: folder)
            folder = folder.deletingLastPathComponent()
        }
    }

    private static func remove(_ url: URL) throws {
        #if os(Linux)
        try FileManager.default.removeItem(at: url)
        #else
        var failure: NSError?
        var result: Result<Void, Error> = .success(())
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: &failure) { ready in
            result = Result { try FileManager.default.removeItem(at: ready) }
        }
        if let failure { throw failure }
        try result.get()
        #endif
    }

    // MARK: Scanning

    func scan() async -> [LocalComic] {
        for source in saved.sources where roots[source.id] == nil {
            guard let bookmark = source.bookmark, let (url, stale) = Self.resolve(bookmark) else { continue }
            _ = Self.beginAccess(url)
            roots[source.id] = url
            if stale, let fresh = try? Self.bookmark(for: url),
               let index = saved.sources.firstIndex(where: { $0.id == source.id }) {
                saved.sources[index].bookmark = fresh
                save()
            }
        }
        var places = [(LocalSource.imported, importFolder)]
        places += saved.sources.compactMap { source in roots[source.id].map { (source, $0) } }
        let list = places
        let files = await Task.detached(priority: .utility) {
            list.flatMap { source, root in Self.files(in: root).map { (source, $0) } }
        }.value
        var seen: Set<String> = []
        found = files.compactMap { source, file in
            let id = Self.identifier(name: file.url.lastPathComponent, size: file.size)
            // The same file in two places is one comic with one bookmark.
            guard seen.insert(id).inserted else { return nil }
            return LocalComic(book: makeBook(id: id, source: source, file: file), source: source.id, folder: file.folder, url: file.url)
        }
        return found
    }

    /// The last scan, with current page counts and progress.
    func comics() -> [LocalComic] {
        found = found.map { comic in
            var book = comic.book
            book.media = media(comic.id, type: book.media.mediaType)
            book.readProgress = saved.progress[comic.id]
            return LocalComic(book: book, source: comic.source, folder: comic.folder, url: comic.url)
        }
        return found
    }

    private func comic(_ id: String) -> LocalComic? { found.first { $0.id == id } }
    func book(_ id: String) -> Book? {
        comics().first { $0.id == id }?.book ?? cloudItem(id).map(makeBook)
    }

    /// The next number in the same series, wherever its file is.
    func nextBook(after id: String) -> Book? {
        guard let current = book(id) else { return nil }
        let local = comics().map(\.book), known = Set(local.map(\.id))
        // Comics from the cloud count too, unless they're also on the iPad.
        let remote = cloud == nil ? [] : Set(offered.keys).union(saved.cloud?.keys.map { $0 } ?? []).subtracting(known).compactMap(book)
        let series = (local + remote).filter { $0.seriesId == current.seriesId }.sorted(by: ComicGroup.inOrder)
        guard let index = series.firstIndex(where: { $0.id == id }), index + 1 < series.count else { return nil }
        return series[index + 1]
    }

    private struct File: Sendable { let url: URL; let folder: [String]; let size: Int64; let date: Date? }

    private static func files(in root: URL, folder: [String] = []) -> [File] {
        guard folder.count < 12 else { return [] }
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        let items = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys),
                                                                  options: [.skipsHiddenFiles, .skipsPackageDescendants])) ?? []
        return items
            .sorted { $0.lastPathComponent.compare($1.lastPathComponent, options: [.numeric, .caseInsensitive]) == .orderedAscending }
            .flatMap { url -> [File] in
                let values = try? url.resourceValues(forKeys: keys)
                if values?.isDirectory == true { return files(in: url, folder: folder + [url.lastPathComponent]) }
                guard ComicFile.extensions.contains(url.pathExtension.lowercased()) else { return [] }
                return [File(url: url, folder: folder, size: Int64(values?.fileSize ?? 0), date: values?.contentModificationDate)]
            }
    }

    private func makeBook(id: String, source: LocalSource, file: File) -> Book {
        let raw = file.url.deletingPathExtension().lastPathComponent
        let name = ComicName(file: raw, folder: file.folder.last ?? source.name)
        return Book(id: id, seriesId: Self.localPrefix + "series-" + Self.hash(ComicName.key(name.series)),
                    seriesTitle: name.series, libraryId: source.id, name: raw, sizeBytes: file.size,
                    lastModified: file.date.map { "\(Int($0.timeIntervalSince1970))" },
                    media: media(id, type: file.url.pathExtension.uppercased()),
                    metadata: BookMetadata(title: name.title, number: name.number, summary: nil, releaseDate: nil),
                    readProgress: saved.progress[id])
    }

    private func makeBook(_ item: CloudItem) -> Book {
        let raw = (item.name as NSString).deletingPathExtension
        let folder = item.url.deletingLastPathComponent().lastPathComponent
        let name = ComicName(file: raw, folder: folder.isEmpty || folder == "/" ? raw : folder)
        let count = saved.cloud?[item.comicID]?.pages.count ?? 0
        return Book(id: item.comicID, seriesId: Self.localPrefix + "series-" + Self.hash(ComicName.key(name.series)),
                    seriesTitle: name.series, libraryId: "cloud", name: raw, sizeBytes: item.size, lastModified: item.modified,
                    media: Media(status: nil, mediaType: item.type.uppercased(), mediaProfile: nil, pagesCount: count, epubDivinaCompatible: nil),
                    metadata: BookMetadata(title: name.title, number: name.number, summary: nil, releaseDate: nil),
                    readProgress: saved.progress[item.comicID])
    }

    private func media(_ id: String, type: String?) -> Media {
        Media(status: nil, mediaType: type, mediaProfile: nil, pagesCount: saved.pages[id]?.count ?? 0, epubDivinaCompatible: nil)
    }

    // MARK: Reading

    /// Lists the pages, opening the file only the first time.
    func pages(_ id: String) async throws -> [BookPage] {
        if isInCloud(id) {
            // Page sizes are only known once each page has been fetched.
            return try await cloudPages(id).indices.map { BookPage(number: $0 + 1, mediaType: nil, width: nil, height: nil) }
        }
        return try await index(id).enumerated().map { offset, page in
            BookPage(number: offset + 1, mediaType: nil, width: page.width, height: page.height)
        }
    }

    private func index(_ id: String) async throws -> [IndexedPage] {
        if let known = saved.pages[id] { return known }
        let pages = try await comicFile(id).index()
        saved.pages[id] = pages
        save()
        return pages
    }

    func pageData(_ id: String, number: Int, for use: Use = .reading, longest: Int = 2600) async throws -> Data {
        if isInCloud(id) {
            let pages = try await cloudPages(id)
            guard pages.indices.contains(number - 1) else { throw ComicFileError.missing }
            return try await remote(id).data(for: pages[number - 1])
        }
        let pages = try await index(id)
        guard pages.indices.contains(number - 1) else { throw ComicFileError.missing }
        return try await comicFile(id, for: use).data(for: pages[number - 1], longest: longest)
    }

    func pageNames(_ id: String) async -> [String] {
        if isInCloud(id) { return (try? await remote(id).list().map(\.name)) ?? [] }
        guard let file = try? comicFile(id, for: .filling) else { return [] }
        return await file.names()
    }

    /// False for files that have to be unpacked from the start, such as CBR.
    func opensAnywhere(_ id: String) async -> Bool {
        guard let file = try? comicFile(id, for: .filling) else { return false }
        return await file.opensAnywhere()
    }

    private func comicFile(_ id: String, for use: Use = .reading) throws -> ComicFile {
        if let ready = open.first(where: { $0.id == id && $0.use == use }) { return ready.comic }
        guard let comic = comic(id) else { throw ComicFileError.missing }
        let file = ComicFile(url: comic.url)
        open.append((id, use, file))
        if open.count > 6 { open.removeFirst() }
        return file
    }

    // MARK: Cloud

    func connect(to client: WebDAVClient?) {
        cloud = client
        offered = [:]
    }

    func offer(_ items: [CloudItem]) {
        for item in items where item.isStreamable { offered[item.comicID] = item }
    }

    /// Comics that were opened from the cloud and aren't on the iPad.
    func cloudBooks() -> [Book] {
        (saved.cloud ?? [:]).values.map(\.item).filter { isInCloud($0.comicID) }.map(makeBook)
    }

    /// True for a cloud comic that has not been downloaded.
    func isInCloud(_ id: String) -> Bool { comic(id) == nil && cloudItem(id) != nil }

    private func cloudItem(_ id: String) -> CloudItem? { offered[id] ?? saved.cloud?[id]?.item }

    private func cloudPages(_ id: String) async throws -> [RemotePage] {
        if let known = saved.cloud?[id]?.pages { return known }
        guard let item = cloudItem(id) else { throw ComicFileError.missing }
        let pages = try await remote(id).pages()
        saved.cloud = (saved.cloud ?? [:]).merging([id: CloudComic(item: item, pages: pages)]) { _, new in new }
        save()
        return pages
    }

    private func remote(_ id: String) throws -> RemoteZip {
        guard let item = cloudItem(id) else { throw ComicFileError.missing }
        guard let cloud else { throw CloudError.unreachable }
        return RemoteZip(size: item.size) { try await cloud.read(item.url, $0) }
    }

    /// Moves a finished download into the imported comics and returns its ID.
    /// Keeps the name of its folder, which may name the series.
    func adopt(_ file: URL, as item: CloudItem) throws -> String {
        let size = Self.size(of: file)
        let id = Self.identifier(name: item.name, size: Int64(size))
        let parent = item.url.deletingLastPathComponent().lastPathComponent
        var folder = importFolder.appendingPathComponent("Cloud")
        if !parent.isEmpty, parent != "/" { folder = folder.appendingPathComponent(parent) }
        var target = folder.appendingPathComponent(item.name)
        if FileManager.default.fileExists(atPath: target.path) {
            if Self.size(of: target) == size {
                try? FileManager.default.removeItem(at: file)
                return id
            }
            // Same name, different comic: keep both.
            folder = folder.appendingPathComponent(String(size))
            target = folder.appendingPathComponent(item.name)
            try? FileManager.default.removeItem(at: target)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: file, to: target)
        return id
    }

    // MARK: Progress

    func progress(_ id: String) -> ReadProgress? { saved.progress[id] }

    func setProgress(_ id: String, page: Int, completed: Bool) {
        saved.progress[id] = ReadProgress(page: page, completed: completed, lastModified: ISO8601DateFormatter().string(from: Date()))
        save()
    }

    func clearProgress(_ id: String) {
        saved.progress[id] = nil
        save()
    }

    // MARK: Identity and access

    static let localPrefix = "local-"

    /// Built from the name and size, so progress survives moving the file to
    /// another folder or linking its folder again.
    static func identifier(name: String, size: Int64) -> String { localPrefix + hash("\(name)|\(size)") }

    private static func hash(_ text: String) -> String {
        var value: UInt64 = 0xcbf29ce484222325          // FNV-1a: stable between launches, unlike hashValue
        for byte in text.precomposedStringWithCanonicalMapping.utf8 { value = (value ^ UInt64(byte)) &* 0x100000001b3 }
        return String(value, radix: 16)
    }

    private static func size(of url: URL) -> Int { (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? -1 }

    #if os(Linux)
    private static func beginAccess(_ url: URL) -> Bool { false }
    private static func endAccess(_ url: URL) {}
    private static func bookmark(for url: URL) throws -> Data { Data(url.path.utf8) }
    private static func resolve(_ data: Data) -> (URL, Bool)? {
        let url = URL(fileURLWithPath: String(decoding: data, as: UTF8.self))
        return FileManager.default.fileExists(atPath: url.path) ? (url, false) : nil
    }
    #else
    private static func beginAccess(_ url: URL) -> Bool { url.startAccessingSecurityScopedResource() }
    private static func endAccess(_ url: URL) { url.stopAccessingSecurityScopedResource() }
    private static func bookmark(for url: URL) throws -> Data { try url.bookmarkData() }
    private static func resolve(_ data: Data) -> (URL, Bool)? {
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale) else { return nil }
        return (url, stale)
    }
    #endif
}

extension Book {
    var isLocal: Bool { id.hasPrefix(LocalLibrary.localPrefix) }
}
