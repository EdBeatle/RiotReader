import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// The usual file for moving subscriptions between feed readers.
enum OPML {
    struct Item: Equatable, Sendable {
        var title: String
        var address: String
        var site: String?
        var folder: String?
    }

    static func parse(_ data: Data) throws -> [Item] {
        if data.range(of: Data("<!ENTITY".utf8)) != nil { throw FeedError.damaged }
        let reader = Reader()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        guard parser.parse(), reader.isOPML else { throw FeedError.damaged }
        guard !reader.items.isEmpty else { throw FeedError.noSubscriptions }
        return reader.items
    }

    static func write(_ items: [Item], date: Date = Date()) -> Data {
        func attribute(_ name: String, _ value: String?) -> String {
            guard let value, !value.isEmpty else { return "" }
            return " \(name)=\"\(escaped(value))\""
        }
        func outline(_ item: Item) -> String {
            "<outline type=\"rss\"" + attribute("text", item.title) + attribute("title", item.title)
                + attribute("xmlUrl", item.address) + attribute("htmlUrl", item.site) + "/>"
        }
        var lines = ["<?xml version=\"1.0\" encoding=\"UTF-8\"?>", "<opml version=\"2.0\">", "  <head>", "    <title>Riot Reader feeds</title>",
                     "    <dateCreated>\(ISO8601DateFormatter().string(from: date))</dateCreated>", "  </head>", "  <body>"]
        lines += items.filter { $0.folder == nil }.map { "    " + outline($0) }
        for (folder, members) in Dictionary(grouping: items.filter { $0.folder != nil }, by: { $0.folder ?? "" }).sorted(by: { $0.key < $1.key }) {
            lines.append("    <outline" + attribute("text", folder) + attribute("title", folder) + ">")
            lines += members.map { "      " + outline($0) }
            lines.append("    </outline>")
        }
        return Data((lines + ["  </body>", "</opml>", ""]).joined(separator: "\n").utf8)
    }

    private static func escaped(_ text: String) -> String {
        let clean = String(String.UnicodeScalarView(text.unicodeScalars.filter { $0.value >= 32 }))
        return clean.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var items: [Item] = []
        var isOPML = false
        /// The outlines around the current one; nil for feeds.
        private var folders: [String?] = []

        func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            if element.lowercased() == "opml" { isOPML = true }
            guard element.lowercased() == "outline" else { return }
            // Readers don't agree on capitals: xmlUrl, xmlURL, xmlurl.
            let values = Dictionary(attributes.map { ($0.key.lowercased(), $0.value.trimmingCharacters(in: .whitespacesAndNewlines)) }, uniquingKeysWith: { a, _ in a })
            let title = [values["title"], values["text"]].compactMap { $0 }.first { !$0.isEmpty }
            if let address = values["xmlurl"], !address.isEmpty {
                items.append(Item(title: title ?? "", address: address, site: values["htmlurl"], folder: folders.compactMap { $0 }.last))
                folders.append(nil)
            } else {
                folders.append(title)
            }
        }

        func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
            if element.lowercased() == "outline", !folders.isEmpty { folders.removeLast() }
        }
    }
}
