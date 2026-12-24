import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Fetches release dates and keeps copies, so the calendar opens at once and
/// works offline. Series you track are saved separately and never expire.
actor ReleaseStore {
    static let mangaSources = [URL(string: "https://mangarelease.github.io/data.json")!,
                               URL(string: "https://raw.githubusercontent.com/mangarelease/mangarelease.github.io/main/data.json")!]

    private struct Saved<T: Codable>: Codable {
        let date: Date
        let value: T
    }

    private let trackedFile: URL
    private let cache: URL
    private let sources: [URL]
    private var metron: MetronClient?
    private var catalog: MangaCatalog?
    private var catalogDate = Date.distantPast
    private var downloading: Task<MangaCatalog, Error>?

    init(trackedFile: URL, cache: URL, sources: [URL] = ReleaseStore.mangaSources) {
        self.trackedFile = trackedFile
        self.cache = cache
        self.sources = sources
        try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
    }

    func connect(to client: MetronClient?) { metron = client }

    // MARK: Tracked series

    func tracked() -> [ReleaseSeries] {
        guard let data = try? Data(contentsOf: trackedFile) else { return [] }
        if let list = try? JSONDecoder().decode([ReleaseSeries].self, from: data) { return list }
        // Set aside a file this version can't read instead of overwriting it.
        let backup = trackedFile.deletingPathExtension().appendingPathExtension("unreadable.json")
        try? FileManager.default.removeItem(at: backup)
        try? FileManager.default.moveItem(at: trackedFile, to: backup)
        return []
    }

    func save(tracked: [ReleaseSeries]) {
        try? JSONEncoder().encode(tracked).write(to: trackedFile, options: .atomic)
    }

    // MARK: Manga

    /// Downloads the calendar at most twice a day. An old copy beats none.
    func manga(refresh: Bool = false) async throws -> MangaCatalog {
        let file = cache.appendingPathComponent("manga.json")
        if catalog == nil, let data = try? Data(contentsOf: file), let saved = try? MangaCatalog(json: data) {
            catalog = saved
            catalogDate = (try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date) ?? .distantPast
        }
        if let catalog, !refresh, Date().timeIntervalSince(catalogDate) < 43_200 { return catalog }
        // One download serves everyone waiting, even if one of them gives up.
        let task = downloading ?? Task { try await self.download(to: file) }
        downloading = task
        do {
            return try await task.value
        } catch {
            if let catalog { return catalog }
            throw error
        }
    }

    private func download(to file: URL) async throws -> MangaCatalog {
        defer { downloading = nil }
        var failure = ReleaseError.unreachable
        for source in sources {
            do {
                let (data, response) = try await URLSession.shared.data(from: source)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ReleaseError.badData }
                let fresh = try MangaCatalog(json: data)
                try? data.write(to: file, options: .atomic)
                catalog = fresh
                catalogDate = Date()
                return fresh
            } catch {
                failure = error is ReleaseError || error is DecodingError ? .badData : .unreachable
            }
        }
        throw failure
    }

    // MARK: Comics

    /// All comics in the week that starts on a day.
    func comics(week start: Day, refresh: Bool = false) async throws -> [Release] {
        try await cached("week-\(start.iso)", refresh: refresh) { try await $0.issues(from: start, to: start.adding(days: 6)) }
    }

    /// Recent and announced issues of one series.
    func comics(series: Int, refresh: Bool = false) async throws -> [Release] {
        try await cached("series-\(series)", refresh: refresh) { try await $0.issues(series: series, from: Day.today.adding(days: -45)) }
    }

    /// The last known issues of a series, without asking Metron.
    func savedComics(series: Int) -> [Release] { read("series-\(series)")?.value ?? [] }

    func search(comics text: String) async throws -> [ReleaseSeries] {
        guard let metron else { return [] }
        return try await metron.search(text)
    }

    private func cached(_ name: String, refresh: Bool, fetch: (MetronClient) async throws -> [Release]) async throws -> [Release] {
        let saved = read(name)
        if let saved, !refresh, Date().timeIntervalSince(saved.date) < 86_400 { return saved.value }
        guard let metron else { return saved?.value ?? [] }
        do {
            let fresh = try await fetch(metron)
            try? JSONEncoder().encode(Saved(date: Date(), value: fresh)).write(to: file(name), options: .atomic)
            return fresh
        } catch let error where !(error is CancellationError) && (error as? ReleaseError) != .badToken {
            if let saved { return saved.value }
            throw error
        }
    }

    private func file(_ name: String) -> URL { cache.appendingPathComponent(name + ".json") }

    private func read(_ name: String) -> Saved<[Release]>? {
        (try? Data(contentsOf: file(name))).flatMap { try? JSONDecoder().decode(Saved<[Release]>.self, from: $0) }
    }
}
