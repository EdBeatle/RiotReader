import Foundation

// Only the fields the app uses. Everything that Komga may omit is optional,
// so a server update that drops a field does not break decoding.

struct PageOf<T: Decodable>: Decodable {
    let content: [T]
    let last: Bool?
    let totalElements: Int?
}

struct Library: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    /// Folder on the server. Komga leaves it blank for non-admin users.
    let root: String?
}

struct SeriesMetadata: Codable, Hashable, Sendable {
    let title: String
    let summary: String?
    let publisher: String?
    let readingDirection: String?
    let status: String?
}

struct Series: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let libraryId: String
    let name: String
    let url: String?
    let booksCount: Int
    let booksReadCount: Int
    let booksUnreadCount: Int
    let booksInProgressCount: Int
    let lastModified: String?
    let metadata: SeriesMetadata

    var title: String { metadata.title.isEmpty ? name : metadata.title }
    /// Books not finished yet, counting the ones already started.
    var remaining: Int { booksUnreadCount + booksInProgressCount }
}

struct Media: Codable, Hashable, Sendable {
    let status: String?
    let mediaType: String?
    let mediaProfile: String?
    let pagesCount: Int
    let epubDivinaCompatible: Bool?
}

struct ReadProgress: Codable, Hashable, Sendable {
    var page: Int
    var completed: Bool
    var lastModified: String?
}

struct BookMetadata: Codable, Hashable, Sendable {
    let title: String
    let number: String?
    let summary: String?
    let releaseDate: String?
}

struct Book: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let seriesId: String
    let seriesTitle: String?
    let libraryId: String
    let name: String
    let sizeBytes: Int64?
    let lastModified: String?
    var media: Media
    let metadata: BookMetadata
    var readProgress: ReadProgress?

    var title: String { metadata.title.isEmpty ? name : metadata.title }

    /// The series, unless it would only repeat the title.
    var seriesLine: String? { seriesTitle == title ? nil : seriesTitle }

    /// Komga serves page images for comics and PDFs, but not for text EPUBs.
    var isReadable: Bool {
        if isLocal { return true }
        guard media.pagesCount > 0, (media.status ?? "READY") == "READY" else { return false }
        return media.mediaProfile != "EPUB" || media.epubDivinaCompatible == true
    }

    var fractionRead: Double {
        guard let progress = readProgress else { return 0 }
        if progress.completed { return 1 }
        return min(1, Double(progress.page) / Double(max(1, media.pagesCount)))
    }
}

struct BookPage: Codable, Hashable, Sendable {
    let number: Int
    let mediaType: String?
    let width: Int?
    let height: Int?
    /// The name inside the comic file; known for Komga books.
    var fileName: String?

    var isLandscape: Bool {
        guard let width, let height else { return false }
        return width > height
    }
}

struct SeriesCollection: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let seriesIds: [String]
}

struct KomgaUser: Codable, Sendable {
    let id: String
    let email: String
}
