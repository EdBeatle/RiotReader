#if canImport(CryptoKit)
import CryptoKit
#endif
import Foundation

/// What a .torrent file says about itself.
struct TorrentFile: Equatable, Sendable {
    struct Entry: Equatable, Hashable, Sendable {
        let path: String
        let size: Int64
    }

    var name: String
    var files: [Entry]
    var isPrivate: Bool
    var trackers: Int
    /// The hash magnets use; nil for the newer kind of torrent that has none.
    var hash: String?

    var size: Int64 { files.reduce(0) { $0 &+ $1.size } }

    /// Checks the whole file, so a broken or renamed one is never sent on.
    init(_ data: Data) throws {
        let bytes = [UInt8](data)
        guard bytes.first == UInt8(ascii: "d") else { throw TorrentError.notTorrent }
        var reader = Bencode(bytes)
        let top = try reader.value()
        guard case .dictionary(let info, let range)? = top["info"] else { throw TorrentError.damaged }
        let body = Bencode.Value.dictionary(info, range)

        func text(_ value: Bencode.Value?) -> String? {
            guard case .bytes(let part)? = value else { return nil }
            return String(bytes: bytes[part], encoding: .utf8) ?? String(bytes: bytes[part], encoding: .isoLatin1)
        }
        guard let title = text(body["name.utf-8"]) ?? text(body["name"]), !title.isEmpty,
              let piece = body["piece length"]?.number, piece > 0 else { throw TorrentError.damaged }
        name = TorrentText.clean(title)
        isPrivate = body["private"]?.number == 1

        var hosts: Set<String> = []
        if let one = text(top["announce"]) { hosts.insert(one) }
        for tier in top["announce-list"]?.items ?? [] { hosts.formUnion(tier.items.compactMap(text)) }
        trackers = hosts.count

        // Older torrents list their files; newer ones have a tree; some have both.
        let pieces: Range<Int>? = if case .bytes(let part)? = body["pieces"] { part } else { nil }
        if let length = body["length"]?.number {
            files = [Entry(path: name, size: length)]
        } else if let list = body["files"]?.items, !list.isEmpty {
            files = try list.map { item in
                let parts = (item["path.utf-8"] ?? item["path"])?.items.compactMap(text) ?? []
                guard let size = item["length"]?.number, !parts.isEmpty else { throw TorrentError.damaged }
                return Entry(path: TorrentText.clean(parts.joined(separator: "/")), size: size)
            }
        } else if let tree = body["file tree"] {
            files = []
            Self.walk(tree, path: [], bytes: bytes, into: &files)
        } else {
            throw TorrentError.damaged
        }
        guard !files.isEmpty, files.allSatisfy({ $0.size >= 0 }) else { throw TorrentError.damaged }
        if let pieces {
            guard !pieces.isEmpty, pieces.count % 20 == 0 else { throw TorrentError.damaged }
            hash = Insecure.SHA1.hash(data: Data(bytes[range])).map { String(format: "%02x", $0) }.joined()
        } else if body["meta version"]?.number != 2 {
            throw TorrentError.damaged
        }
    }

    private static func walk(_ node: Bencode.Value, path: [String], bytes: [UInt8], into files: inout [Entry]) {
        guard case .dictionary(let pairs, _) = node else { return }
        for (key, value) in pairs {
            if key.isEmpty {
                if let size = value["length"]?.number { files.append(Entry(path: TorrentText.clean(path.joined(separator: "/")), size: size)) }
            } else {
                walk(value, path: path + [key], bytes: bytes, into: &files)
            }
        }
    }
}

/// The simple format torrent files are written in.
struct Bencode {
    enum Value {
        case number(Int64)
        /// Where the text is; most of a torrent is checksums nobody needs copied.
        case bytes(Range<Int>)
        case list([Value])
        case dictionary([String: Value], Range<Int>)

        var number: Int64? { if case .number(let value) = self { return value } else { return nil } }
        var items: [Value] { if case .list(let value) = self { return value } else { return [] } }
        subscript(key: String) -> Value? { if case .dictionary(let pairs, _) = self { return pairs[key] } else { return nil } }
    }

    private let bytes: [UInt8]
    private var at = 0

    init(_ bytes: [UInt8]) { self.bytes = bytes }

    mutating func value(depth: Int = 0) throws -> Value {
        // Deep nesting has no use here and could exhaust memory.
        guard depth < 60, at < bytes.count else { throw TorrentError.damaged }
        let start = at
        switch bytes[at] {
        case UInt8(ascii: "i"):
            at += 1
            return .number(try digits(until: UInt8(ascii: "e"), allowsMinus: true))
        case UInt8(ascii: "l"):
            at += 1
            var items: [Value] = []
            while try !ends() { items.append(try value(depth: depth + 1)) }
            return .list(items)
        case UInt8(ascii: "d"):
            at += 1
            var pairs: [String: Value] = [:]
            while try !ends() {
                let key = try string()
                pairs[String(decoding: bytes[key], as: UTF8.self)] = try value(depth: depth + 1)
            }
            return .dictionary(pairs, start..<at)
        default:
            return .bytes(try string())
        }
    }

    private mutating func ends() throws -> Bool {
        guard at < bytes.count else { throw TorrentError.damaged }
        guard bytes[at] == UInt8(ascii: "e") else { return false }
        at += 1
        return true
    }

    private mutating func string() throws -> Range<Int> {
        let count = try digits(until: UInt8(ascii: ":"), allowsMinus: false)
        guard count <= Int64(bytes.count - at) else { throw TorrentError.damaged }
        let start = at
        at += Int(count)
        return start..<at
    }

    private mutating func digits(until end: UInt8, allowsMinus: Bool) throws -> Int64 {
        guard let stop = bytes[at...].prefix(22).firstIndex(of: end), stop > at,
              let text = String(bytes: bytes[at..<stop], encoding: .ascii), let value = Int64(text),
              text.first != "+", allowsMinus || value >= 0 && text.first != "-" else { throw TorrentError.damaged }
        at = stop + 1
        return value
    }
}

enum TorrentText {
    /// Names come from strangers: hidden characters could disguise them.
    static func clean(_ text: String) -> String {
        let hidden = CharacterSet.controlCharacters
            .union(CharacterSet(charactersIn: "\u{200B}\u{200E}\u{200F}"))
            .union(CharacterSet(charactersIn: "\u{202A}"..."\u{202E}"))
            .union(CharacterSet(charactersIn: "\u{2066}"..."\u{2069}"))
        let kept = String(String.UnicodeScalarView(text.unicodeScalars.filter { !hidden.contains($0) }))
        return String(kept.trimmingCharacters(in: .whitespacesAndNewlines).prefix(400))
    }
}
