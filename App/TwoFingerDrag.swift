import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Two fingers dragged up or down together. The standard pan recognizer loses
/// to pinching as soon as the fingers drift, and carries on when one lifts.
final class TwoFingerDrag: UIGestureRecognizer {
    /// Points moved since the last call, down being positive.
    private(set) var step: CGFloat = 0
    private var fingers: [UITouch] = []
    private var start: [CGPoint] = []
    private var lastY: CGFloat = 0

    private var points: [CGPoint] { fingers.map { $0.location(in: view) } }
    private var isDragging: Bool { state == .began || state == .changed }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard state == .possible else {
            touches.forEach { ignore($0, for: event) }
            return
        }
        fingers += touches
        if fingers.count == 2 { start = points }
        if fingers.count > 2 { state = .failed }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard fingers.count == 2 else { return }
        let now = points
        let y = (now[0].y + now[1].y) / 2
        if isDragging {
            step = y - lastY
            lastY = y
            state = .changed
            return
        }
        switch TwoFingers.intent(from: start, to: now) {
        case .unclear: break
        case .other: state = .failed
        case .drag:
            step = 0
            lastY = y
            state = .began
        }
    }

    /// It takes both fingers: lifting either one ends it.
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard touches.contains(where: fingers.contains) else { return }
        state = isDragging ? .ended : .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        state = isDragging ? .cancelled : .failed
    }

    override func reset() {
        super.reset()
        fingers = []
        start = []
        step = 0
    }
}
