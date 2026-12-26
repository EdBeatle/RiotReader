import Foundation
#if canImport(CArchive)
import CArchive
#endif

/// Where a page's bytes are inside a ZIP file on a server.
struct RemotePage: Codable, Hashable, Sendable {
    let offset: Int64
    let packed: Int64
    let size: Int64
    let method: Int
    let headerExtra: Int
}

/// Reads single files out of a ZIP without having all of it. A ZIP keeps its
/// table of contents at the end, so two small reads are enough to list it.
struct RemoteZip: Sendable {
    let size: Int64
    let read: @Sendable (Range<Int64>) async throws -> Data

    private static let broken = ComicFileError.unreadable("unexpected ZIP layout")

    /// The pages in reading order.
    func pages() async throws -> [RemotePage] {
        try await list().sorted { ComicFile.comesFirst($0.name, $1.name) }.map(\.page)
    }

    /// Every page with its name.
    func list() async throws -> [(name: String, page: RemotePage)] {
        guard size > 22 else { throw Self.broken }
        let tailStart = max(0, size - 131_072)
        let tail = [UInt8](try await read(tailStart..<size))
        guard tail.count == Int(size - tailStart), let end = Self.endRecord(in: tail) else { throw Self.broken }

        var count = Self.number(tail, end + 10, 2)
        var length = Self.number(tail, end + 12, 4)
        var start = Self.number(tail, end + 16, 4)
        // Files over 4 GB store the real numbers in a second record.
        if count == 0xFFFF || length == 0xFFFF_FFFF || start == 0xFFFF_FFFF {
            guard end >= 20, Self.number(tail, end - 20, 4) == 0x0706_4B50 else { throw Self.broken }
            let at = Self.number(tail, end - 12, 8)
            guard at >= 0, at + 56 <= size else { throw Self.broken }
            let record = at >= tailStart ? Array(tail[Int(at - tailStart)...].prefix(56)) : [UInt8](try await read(at..<(at + 56)))
            guard record.count == 56, Self.number(record, 0, 4) == 0x0606_4B50 else { throw Self.broken }
            count = Self.number(record, 32, 8)
            length = Self.number(record, 40, 8)
            start = Self.number(record, 48, 8)
        }
        guard start >= 0, length >= 0, length < 100_000_000, start + length <= size else { throw Self.broken }
        let list = start >= tailStart
            ? Array(tail[Int(start - tailStart)..<Int(start - tailStart + length)])
            : [UInt8](try await read(start..<(start + length)))
        return try Self.pages(in: list, count: count)
    }

    private static func pages(in list: [UInt8], count: Int64) throws -> [(name: String, page: RemotePage)] {
        var found: [(name: String, page: RemotePage)] = []
        var i = 0
        var seen: Int64 = 0
        while seen < count {
            guard number(list, i, 4) == 0x0201_4B50 else { throw broken }
            seen += 1
            let flags = number(list, i + 8, 2)
            let method = Int(number(list, i + 10, 2))
            var packed = number(list, i + 20, 4), size = number(list, i + 24, 4), offset = number(list, i + 42, 4)
            let nameLength = Int(number(list, i + 28, 2)), extraLength = Int(number(list, i + 30, 2)), commentLength = Int(number(list, i + 32, 2))
            let nameStart = i + 46, extraStart = nameStart + nameLength, next = extraStart + extraLength + commentLength
            guard next <= list.count else { throw broken }
            let raw = Array(list[nameStart..<extraStart])
            // 64-bit values, in this order, only for the fields that overflowed.
            var e = extraStart
            while e + 4 <= extraStart + extraLength {
                let id = number(list, e, 2), length = Int(number(list, e + 2, 2))
                if id == 1 {
                    var v = e + 4
                    for field in [\Fields.size, \Fields.packed, \Fields.offset] {
                        var fields = Fields(size: size, packed: packed, offset: offset)
                        if fields[keyPath: field] == 0xFFFF_FFFF, v + 8 <= e + 4 + length {
                            fields[keyPath: field] = number(list, v, 8)
                            v += 8
                        }
                        (size, packed, offset) = (fields.size, fields.packed, fields.offset)
                    }
                }
                e += 4 + length
            }
            i = next
            let name = (String(bytes: raw, encoding: .utf8) ?? String(raw.map { Character(UnicodeScalar($0)) }))
                .replacingOccurrences(of: "\\", with: "/")
            guard ComicFile.isPage(name) else { continue }
            if flags & 1 != 0 { throw ComicFileError.unreadable("Encryption") }
            guard method == 0 || method == 8 else { throw broken }
            found.append((name, RemotePage(offset: offset, packed: packed, size: size, method: method, headerExtra: nameLength + extraLength)))
        }
        guard !found.isEmpty else { throw ComicFileError.empty }
        return found
    }

    private struct Fields { var size, packed, offset: Int64 }

    func data(for page: RemotePage) async throws -> Data {
        guard page.packed > 0, page.packed < 300_000_000, page.offset >= 0, page.offset + page.packed < size else { throw Self.broken }
        // The entry's own header may be a little longer than the table says.
        let wanted = min(size, page.offset + 30 + Int64(page.headerExtra) + 256 + page.packed)
        var bytes = try await read(page.offset..<wanted)
        let header = [UInt8](bytes.prefix(30))
        guard header.count == 30, Self.number(header, 0, 4) == 0x0403_4B50 else { throw Self.broken }
        let start = 30 + Int(Self.number(header, 26, 2) + Self.number(header, 28, 2))
        let end = start + Int(page.packed)
        if end > bytes.count {
            guard page.offset + Int64(end) <= size else { throw Self.broken }
            bytes += try await read((page.offset + Int64(bytes.count))..<(page.offset + Int64(end)))
        }
        guard bytes.count >= end else { throw Self.broken }
        let packed = bytes.subdata(in: (bytes.startIndex + start)..<(bytes.startIndex + end))
        return page.method == 0 ? packed : try Self.inflated(packed, size: Int(page.size))
    }

    private static func inflated(_ packed: Data, size: Int) throws -> Data {
        guard size > 0, size < 300_000_000 else { throw broken }
        var output = Data(count: size)
        let written = output.withUnsafeMutableBytes { out in
            packed.withUnsafeBytes { source in
                riot_inflate(source.bindMemory(to: UInt8.self).baseAddress, packed.count, out.bindMemory(to: UInt8.self).baseAddress, size)
            }
        }
        guard written == size else { throw broken }
        return output
    }

    private static func number(_ bytes: [UInt8], _ at: Int, _ count: Int) -> Int64 {
        guard at >= 0, at + count <= bytes.count else { return -1 }
        return (0..<count).reduce(Int64(0)) { $0 | Int64(truncatingIfNeeded: UInt64(bytes[at + $1]) << UInt64(8 * $1)) }
    }

    /// The end record is the one whose comment runs exactly to the end of the
    /// file; the same four bytes may also turn up inside the comment.
    private static func endRecord(in bytes: [UInt8]) -> Int? {
        var fallback: Int?
        var i = bytes.count - 22
        while i >= 0 {
            if bytes[i] == 0x50, bytes[i + 1] == 0x4B, bytes[i + 2] == 5, bytes[i + 3] == 6 {
                if i + 22 + Int(number(bytes, i + 20, 2)) == bytes.count { return i }
                fallback = fallback ?? i
            }
            i -= 1
        }
        return fallback
    }
}
