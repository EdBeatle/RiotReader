import Foundation

/// Rebuilds the server's folder structure from series paths, because Komga
/// itself shows every nested folder as a flat series.
struct FolderNode: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    var folders: [FolderNode] = []
    /// Series whose own folder sits directly in this one.
    var series: [Series] = []

    var seriesCount: Int { series.count + folders.reduce(0) { $0 + $1.seriesCount } }
    var coverSeries: Series? { series.first ?? folders.lazy.compactMap(\.coverSeries).first }

    /// Returns nil when Komga hides paths, which it does for non-admin users.
    static func build(library: Library, series: [Series]) -> FolderNode? {
        let located = series.compactMap { item in
            item.url.flatMap { $0.isEmpty ? nil : (path: components($0), series: item) }
        }
        guard !located.isEmpty else { return nil }
        let root = components(library.root ?? "")
        let entries = located.map { entry in
            (path: entry.path.starts(with: root) ? Array(entry.path.dropFirst(root.count)) : entry.path,
             series: entry.series)
        }
        return node(id: library.id, name: library.name, entries: entries[...])
    }

    private static func node(id: String, name: String,
                             entries: ArraySlice<(path: [String], series: Series)>) -> FolderNode {
        var node = FolderNode(id: id, name: name)
        var groups: [String: [(path: [String], series: Series)]] = [:]
        for entry in entries {
            if entry.path.count <= 1 {
                node.series.append(entry.series)
            } else {
                groups[entry.path[0], default: []].append((Array(entry.path.dropFirst()), entry.series))
            }
        }
        node.folders = groups.keys.sorted { natural($0, $1) }.map { key in
            Self.node(id: id + "/" + key, name: key, entries: groups[key]![...])
        }
        node.series.sort { natural($0.title, $1.title) }
        // Comics in "Batman" itself plus subfolders: show both under one folder.
        for index in node.folders.indices {
            if let own = node.series.firstIndex(where: { lastComponent($0) == node.folders[index].name }) {
                node.folders[index].series.insert(node.series.remove(at: own), at: 0)
            }
        }
        return node
    }

    private static func lastComponent(_ series: Series) -> String { components(series.url ?? "").last ?? "" }

    private static func components(_ path: String) -> [String] {
        path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).map(String.init)
    }

    private static func natural(_ a: String, _ b: String) -> Bool {
        a.compare(b, options: [.numeric, .caseInsensitive]) == .orderedAscending
    }
}
