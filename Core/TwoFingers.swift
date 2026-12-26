import Foundation

/// Tells a drag with two fingers from a pinch, from where they started and
/// where they are now.
enum TwoFingers {
    enum Intent { case unclear, drag, other }

    static func intent(from start: [CGPoint], to now: [CGPoint]) -> Intent {
        guard start.count == 2, now.count == 2 else { return .other }
        func distance(_ p: [CGPoint]) -> CGFloat { hypot(p[0].x - p[1].x, p[0].y - p[1].y) }
        let first = CGPoint(x: now[0].x - start[0].x, y: now[0].y - start[0].y)
        let second = CGPoint(x: now[1].x - start[1].x, y: now[1].y - start[1].y)
        let across = abs(first.x + second.x) / 2, along = abs(first.y + second.y) / 2
        let spread = abs(distance(now) - distance(start))
        // Fingers going opposite ways mean a pinch, whatever their distance.
        let isOpposed = first.y * second.y < 0 && min(abs(first.y), abs(second.y)) > 5
        if along > 10, along > across * 1.2, along > spread, !isOpposed { return .drag }
        if spread > 12 || across > 16 || isOpposed { return .other }
        return .unclear
    }
}
