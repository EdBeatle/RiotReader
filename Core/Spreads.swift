import Foundation

/// One screen of the reader: a single page, or two side by side.
struct Spread: Equatable, Sendable {
    /// Page numbers in reading order, starting at 1.
    let pages: [Int]
    var first: Int { pages.first ?? 1 }
    var last: Int { pages.last ?? 1 }
}

enum SpreadBuilder {
    /// Pairs pages the way a printed book does: the cover stands alone, and so
    /// does any page that is already a double-page scan.
    /// - Parameter shifted: pairs from page 1, for scans where the default puts
    ///   two halves of a drawing on different screens.
    static func build(pages: [BookPage], double: Bool, shifted: Bool = false) -> [Spread] {
        guard double else { return pages.map { Spread(pages: [$0.number]) } }
        var result: [Spread] = []
        var index = 0
        if !shifted, let cover = pages.first {
            result.append(Spread(pages: [cover.number]))
            index = 1
        }
        while index < pages.count {
            let page = pages[index]
            if !page.isLandscape, index + 1 < pages.count, !pages[index + 1].isLandscape {
                result.append(Spread(pages: [page.number, pages[index + 1].number]))
                index += 2
            } else {
                result.append(Spread(pages: [page.number]))
                index += 1
            }
        }
        return result
    }

    static func index(of page: Int, in spreads: [Spread]) -> Int {
        spreads.firstIndex { $0.pages.contains(page) } ?? max(0, min(spreads.count - 1, page - 1))
    }
}
