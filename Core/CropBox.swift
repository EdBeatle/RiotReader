import Foundation

/// A rectangle dragged out over a page: new from empty space, moved from the
/// inside, resized from a corner.
struct CropBox: Equatable, Sendable {
    private enum Grip: Equatable { case none, new(CGPoint), move(CGSize), corner(CGPoint) }

    let area: CGRect
    private(set) var rect: CGRect
    private var grip = Grip.none

    static let reach: CGFloat = 28
    static let smallest: CGFloat = 24

    init(area: CGRect) {
        self.area = area
        rect = area
    }

    var isEverything: Bool { rect == area }

    mutating func select(_ new: CGRect) { rect = new.intersection(area) }

    mutating func begin(at point: CGPoint) {
        // The corner that stays put is the one opposite the finger.
        let corners = [(CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.maxY)),
                       (CGPoint(x: rect.maxX, y: rect.minY), CGPoint(x: rect.minX, y: rect.maxY)),
                       (CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.minY)),
                       (CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.minY))]
        if !isEverything, let corner = corners.first(where: { abs($0.0.x - point.x) < Self.reach && abs($0.0.y - point.y) < Self.reach }) {
            grip = .corner(corner.1)
        } else if !isEverything, rect.contains(point) {
            grip = .move(CGSize(width: point.x - rect.minX, height: point.y - rect.minY))
        } else {
            grip = .new(clamped(point))
        }
    }

    mutating func drag(to point: CGPoint) {
        switch grip {
        case .none: break
        case .new(let start), .corner(let start):
            let end = clamped(point)
            let box = CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
            if box.width >= Self.smallest, box.height >= Self.smallest { rect = box }
        case .move(let offset):
            let x = min(max(area.minX, point.x - offset.width), area.maxX - rect.width)
            let y = min(max(area.minY, point.y - offset.height), area.maxY - rect.height)
            rect = CGRect(x: x, y: y, width: rect.width, height: rect.height)
        }
    }

    mutating func end() { grip = .none }

    /// The selection in the pixels of an image that fills `area`.
    func pixels(in size: CGSize) -> CGRect {
        guard area.width > 0, area.height > 0 else { return .zero }
        let x = size.width / area.width, y = size.height / area.height
        let left = ((rect.minX - area.minX) * x).rounded(), top = ((rect.minY - area.minY) * y).rounded()
        let right = ((rect.maxX - area.minX) * x).rounded(), bottom = ((rect.maxY - area.minY) * y).rounded()
        return CGRect(x: left, y: top, width: min(right, size.width) - left, height: min(bottom, size.height) - top)
    }

    private func clamped(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(max(p.x, area.minX), area.maxX), y: min(max(p.y, area.minY), area.maxY))
    }
}
