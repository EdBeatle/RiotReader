import SwiftUI
import UIKit

/// Everything the page view needs to draw itself.
struct PageLayout: Equatable {
    var book: Book
    var pages: [BookPage]
    var spreads: [Spread]
    var direction: Direction
    var fit: FitMode
    var autoSingle: FitMode
    var autoWide: FitMode
    var background: UInt32
    var foreground: UInt32
    var tapZones: Bool
    var scrollFirst: Bool
    var animated: Bool
}

struct PageScroller: UIViewControllerRepresentable {
    let layout: PageLayout
    let index: Int
    let images: ImageLoader
    let onMove: (Int) -> Void
    let onTap: () -> Void
    let onEnd: () -> Void
    /// Reports the real size of a page once its image has loaded.
    let onPage: (Int, CGSize) -> Void
    /// Part of the screen's height moved, up being positive; nil when it ends.
    let onBrightness: (Double?) -> Void

    func makeUIViewController(context: Context) -> PageScrollerController {
        PageScrollerController(layout: layout, index: index, images: images)
    }

    func updateUIViewController(_ controller: PageScrollerController, context: Context) {
        controller.onMove = onMove
        controller.onTap = onTap
        controller.onEnd = onEnd
        controller.onBrightness = onBrightness
        controller.onPage = onPage
        controller.update(layout: layout, index: index)
    }
}

final class PageScrollerController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout,
                                    UIGestureRecognizerDelegate {
    var onMove: (Int) -> Void = { _ in }
    var onTap: () -> Void = {}
    var onEnd: () -> Void = {}
    var onBrightness: (Double?) -> Void = { _ in }
    var onPage: (Int, CGSize) -> Void = { _, _ in }

    private var layout: PageLayout
    private var index: Int
    private let images: ImageLoader
    private let flow = UICollectionViewFlowLayout()
    private lazy var collection = UICollectionView(frame: .zero, collectionViewLayout: flow)
    private let doubleTap = UITapGestureRecognizer()
    private let twoFingers = TwoFingerDrag()
    private var laidOutSize = CGSize.zero
    private var prefetch: Task<Void, Never>?

    private var isVertical: Bool { layout.direction == .vertical }
    private var isReversed: Bool { layout.direction == .rightToLeft }

    init(layout: PageLayout, index: Int, images: ImageLoader) {
        self.layout = layout
        self.index = index
        self.images = images
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        flow.minimumLineSpacing = 0
        flow.minimumInteritemSpacing = 0
        collection.contentInsetAdjustmentBehavior = .never
        collection.showsHorizontalScrollIndicator = false
        collection.dataSource = self
        collection.delegate = self
        collection.register(SpreadCell.self, forCellWithReuseIdentifier: "spread")
        view.addSubview(collection)

        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        doubleTap.addTarget(self, action: #selector(doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.delegate = self
        tap.require(toFail: doubleTap)
        collection.addGestureRecognizer(tap)
        collection.addGestureRecognizer(doubleTap)

        // Pages follow one finger, so two are free for brightness.
        collection.panGestureRecognizer.maximumNumberOfTouches = 1
        twoFingers.addTarget(self, action: #selector(twoFingersMoved(_:)))
        twoFingers.delegate = self
        view.addGestureRecognizer(twoFingers)
        applyStyle()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
        prefetchNearby()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard view.bounds.size != laidOutSize, view.bounds.width > 0 else { return }
        laidOutSize = view.bounds.size
        collection.frame = view.bounds
        flow.invalidateLayout()
        collection.layoutIfNeeded()
        scroll(to: index, animated: false)
    }

    // MARK: Updates from SwiftUI

    func update(layout new: PageLayout, index newIndex: Int) {
        guard isViewLoaded else {
            layout = new
            index = newIndex
            return
        }
        if new != layout {
            layout = new
            index = newIndex
            applyStyle()
            collection.reloadData()
            collection.layoutIfNeeded()
            scroll(to: index, animated: false)
            prefetchNearby()
        } else if newIndex != index {
            index = newIndex
            scroll(to: index, animated: false)
            prefetchNearby()
        }
    }

    private func applyStyle() {
        view.backgroundColor = UIColor(hex: layout.background)
        collection.backgroundColor = view.backgroundColor
        flow.scrollDirection = isVertical ? .vertical : .horizontal
        collection.isPagingEnabled = !isVertical
        collection.alwaysBounceHorizontal = !isVertical
        collection.alwaysBounceVertical = isVertical
    }

    // MARK: Position

    /// Right-to-left books are laid out back to front, so swiping feels natural.
    private func item(for index: Int) -> Int { isReversed ? layout.spreads.count - 1 - index : index }

    private func scroll(to index: Int, animated: Bool) {
        guard layout.spreads.indices.contains(index), collection.bounds.width > 0 else { return }
        if isVertical {
            let path = IndexPath(item: index, section: 0)
            guard let frame = flow.layoutAttributesForItem(at: path)?.frame else { return }
            let limit = max(0, flow.collectionViewContentSize.height - collection.bounds.height)
            collection.setContentOffset(CGPoint(x: 0, y: min(frame.minY, limit)), animated: animated)
        } else {
            let x = CGFloat(item(for: index)) * collection.bounds.width
            collection.setContentOffset(CGPoint(x: x, y: 0), animated: animated)
        }
    }

    private func visibleIndex() -> Int {
        if isVertical {
            let bottom = flow.collectionViewContentSize.height - collection.bounds.height
            if collection.contentOffset.y >= bottom - 2 { return layout.spreads.count - 1 }
            let middle = CGPoint(x: collection.bounds.midX, y: collection.bounds.midY)
            return collection.indexPathForItem(at: middle)?.item ?? index
        }
        let item = Int((collection.contentOffset.x / max(1, collection.bounds.width)).rounded())
        return self.item(for: max(0, min(layout.spreads.count - 1, item)))
    }

    private func settled() {
        guard !layout.spreads.isEmpty else { return }
        let new = visibleIndex()
        guard new != index else { return }
        index = new
        onMove(new)
        prefetchNearby()
    }

    private func turn(_ step: Int) {
        if isVertical {
            let limit = max(0, flow.collectionViewContentSize.height - collection.bounds.height)
            if step > 0 && collection.contentOffset.y >= limit - 2 { onEnd(); return }
            let y = collection.contentOffset.y + CGFloat(step) * collection.bounds.height * 0.85
            collection.setContentOffset(CGPoint(x: 0, y: max(0, min(limit, y))), animated: layout.animated)
            if !layout.animated { settled() }
            return
        }
        // Show the rest of a page that doesn't fit before leaving it.
        if layout.scrollFirst, let cell = collection.cellForItem(at: IndexPath(item: item(for: index), section: 0)) as? SpreadCell,
           cell.showMore(step, animated: layout.animated) { return }
        let new = index + step
        guard new >= 0 else { return }
        guard new < layout.spreads.count else { onEnd(); return }
        index = new
        scroll(to: new, animated: layout.animated)
        onMove(new)
        prefetchNearby()
    }

    private func prefetchNearby() {
        prefetch?.cancel()
        let nearby = [index + 1, index + 2, index - 1].filter(layout.spreads.indices.contains)
        let numbers = nearby.flatMap { layout.spreads[$0].pages }
        let images = self.images, book = layout.book
        prefetch = Task { [weak self] in
            for number in numbers {
                if Task.isCancelled { return }
                if let image = try? await images.page(book: book, number: number), !Task.isCancelled {
                    self?.onPage(number, image.size)
                }
            }
        }
    }

    // MARK: Scrolling

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { settled() }
    /// Page turns already know where they are going; only free scrolling asks.
    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) { if isVertical { settled() } }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { settled() }
        // Pulling past the last page asks for the next book.
        let pulled: CGFloat
        if isVertical {
            pulled = scrollView.contentOffset.y + scrollView.bounds.height - max(scrollView.contentSize.height, scrollView.bounds.height)
        } else if isReversed {
            pulled = -scrollView.contentOffset.x
        } else {
            pulled = scrollView.contentOffset.x + scrollView.bounds.width - scrollView.contentSize.width
        }
        if pulled > 60 { onEnd() }
    }

    // MARK: Taps and keys

    private func isEdge(_ point: CGPoint) -> Bool {
        guard layout.tapZones else { return false }
        let width = view.bounds.width
        return point.x < width * 0.28 || point.x > width * 0.72
    }

    @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
        let point = recognizer.location(in: view)
        guard isEdge(point) else { onTap(); return }
        let forward = (point.x > view.bounds.midX) != isReversed
        turn(forward ? 1 : -1)
    }

    @objc private func doubleTapped(_ recognizer: UITapGestureRecognizer) {
        guard !isVertical, let path = collection.indexPathForItem(at: recognizer.location(in: collection)),
              let cell = collection.cellForItem(at: path) as? SpreadCell else { return }
        cell.toggleZoom(at: recognizer.location(in: cell))
    }

    /// Double taps only count in the middle, so edge taps turn pages at once
    /// instead of waiting to see whether a second tap follows.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        gestureRecognizer !== doubleTap || !isEdge(touch.location(in: view))
    }

    /// The first finger may already be dragging the page when the second lands.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        gestureRecognizer === twoFingers || other === twoFingers
    }

    /// Zooming waits until it's clear that the fingers aren't moving together.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        gestureRecognizer === twoFingers && other is UIPinchGestureRecognizer
    }

    /// Lets go of the page if the first finger had started to drag it.
    private func releasePage() {
        for cell in collection.visibleCells { (cell as? SpreadCell)?.stopDragging() }
        collection.panGestureRecognizer.isEnabled = false
        collection.panGestureRecognizer.isEnabled = true
        if !isVertical { scroll(to: index, animated: true) }
    }

    @objc private func twoFingersMoved(_ recognizer: TwoFingerDrag) {
        switch recognizer.state {
        case .began:
            releasePage()
            onBrightness(0)
        case .changed:
            onBrightness(-Double(recognizer.step / max(1, view.bounds.height)))
        case .ended, .cancelled, .failed:
            onBrightness(nil)
        default: break
        }
    }

    override var canBecomeFirstResponder: Bool { true }

    override var keyCommands: [UIKeyCommand]? {
        let commands = [UIKeyCommand.inputLeftArrow, UIKeyCommand.inputRightArrow, UIKeyCommand.inputUpArrow,
                        UIKeyCommand.inputDownArrow, " "].map {
            UIKeyCommand(input: $0, modifierFlags: [], action: #selector(keyPressed(_:)))
        }
        commands.forEach { $0.wantsPriorityOverSystemBehavior = true }
        return commands
    }

    @objc private func keyPressed(_ command: UIKeyCommand) {
        switch command.input {
        case UIKeyCommand.inputLeftArrow: turn(isReversed ? 1 : -1)
        case UIKeyCommand.inputRightArrow: turn(isReversed ? -1 : 1)
        case UIKeyCommand.inputUpArrow: turn(-1)
        default: turn(1)
        }
    }

    // MARK: Cells

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        layout.spreads.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "spread", for: indexPath) as! SpreadCell
        let spread = layout.spreads[item(for: indexPath.item)]
        cell.show(spread, layout: layout, images: images) { [weak self] in self?.onPage($0, $1) }
        return cell
    }

    /// A page you come back to starts at its top again, not where you left it.
    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        (cell as? SpreadCell)?.resetPosition()
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout,
                        sizeForItemAt indexPath: IndexPath) -> CGSize {
        let bounds = view.bounds.size
        guard isVertical else { return bounds }
        let aspect = layout.spreads[indexPath.item].pages.first.map { layout.aspect(ofPage: $0) } ?? PageLayout.usualAspect
        return CGSize(width: bounds.width, height: (bounds.width / aspect).rounded())
    }
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

extension PageLayout {
    static let usualAspect: CGFloat = 0.66

    /// Width divided by height.
    func aspect(ofPage number: Int) -> CGFloat {
        guard pages.indices.contains(number - 1), let width = pages[number - 1].width,
              let height = pages[number - 1].height, width > 0, height > 0 else { return Self.usualAspect }
        return CGFloat(width) / CGFloat(height)
    }
}

/// One screen: one or two pages inside a zoomable scroll view.
final class SpreadCell: UICollectionViewCell, UIScrollViewDelegate {
    private let scroll = UIScrollView()
    private let content = UIView()
    private var slots: [PageSlot] = []
    private var fit = FitMode.page
    private var autoSingle = FitMode.width
    private var autoWide = FitMode.height
    private var isReversed = false
    private var isVertical = false
    private var laidOutSize = CGSize.zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        scroll.delegate = self
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.minimumZoomScale = 1
        scroll.bouncesZoom = true
        scroll.panGestureRecognizer.maximumNumberOfTouches = 1
        scroll.addSubview(content)
        contentView.addSubview(scroll)
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    override func prepareForReuse() {
        super.prepareForReuse()
        clear()
    }

    private func clear() {
        for slot in slots {
            slot.stop()
            slot.removeFromSuperview()
        }
        slots = []
    }

    func show(_ spread: Spread, layout: PageLayout, images: ImageLoader, onPage: @escaping (Int, CGSize) -> Void) {
        clear()
        fit = layout.fit
        autoSingle = layout.autoSingle
        autoWide = layout.autoWide
        isReversed = layout.direction == .rightToLeft
        isVertical = layout.direction == .vertical
        scroll.isScrollEnabled = !isVertical
        scroll.maximumZoomScale = isVertical ? 1 : 5
        slots = spread.pages.map { number in
            let slot = PageSlot(aspect: layout.aspect(ofPage: number), color: UIColor(hex: layout.foreground))
            slot.onAspect = { [weak self] in self?.arrange() }
            slot.onSize = { onPage(number, $0) }
            slot.load(book: layout.book, number: number, images: images)
            content.addSubview(slot)
            return slot
        }
        laidOutSize = .zero
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard contentView.bounds.size != laidOutSize else { return }
        laidOutSize = contentView.bounds.size
        arrange()
    }

    /// Sizes the pages for the chosen fit and returns to the unzoomed state.
    private func arrange() {
        let bounds = contentView.bounds.size
        guard bounds.width > 0, bounds.height > 0, !slots.isEmpty else { return }
        scroll.zoomScale = 1
        scroll.frame = contentView.bounds
        let aspect = slots.reduce(0) { $0 + $1.aspect }
        let height: CGFloat
        // Two pages side by side count as wide.
        let chosen = fit == .automatic ? (aspect > 1 ? autoWide : autoSingle) : fit
        switch isVertical ? FitMode.page : chosen {
        case .automatic, .page: height = min(bounds.height, bounds.width / aspect)
        case .width: height = bounds.width / aspect
        case .height: height = bounds.height
        }
        var x: CGFloat = 0
        for slot in isReversed ? slots.reversed() : slots {
            let width = height * slot.aspect
            slot.frame = CGRect(x: x, y: 0, width: width, height: height)
            x += width
        }
        content.frame = CGRect(x: 0, y: 0, width: x, height: height)
        scroll.contentSize = content.frame.size
        center()
        // Start at the top, on the side where reading starts.
        let startX = isReversed ? max(-scroll.contentInset.left, x - bounds.width) : -scroll.contentInset.left
        scroll.contentOffset = CGPoint(x: startX, y: -scroll.contentInset.top)
    }

    /// Cancels a drag that is under way.
    func stopDragging() {
        scroll.panGestureRecognizer.isEnabled = false
        scroll.panGestureRecognizer.isEnabled = true
    }

    func resetPosition() {
        if laidOutSize != .zero { arrange() }
    }

    /// Moves on within an oversized page: down first, then sideways in reading
    /// order. Returns false when there is nothing left to show in that direction.
    func showMore(_ step: Int, animated: Bool) -> Bool {
        guard !isVertical, scroll.zoomScale <= 1.01 else { return false }
        let slack: CGFloat = 8
        var target = scroll.contentOffset
        let maxY = scroll.contentSize.height - scroll.bounds.height
        let maxX = scroll.contentSize.width - scroll.bounds.width
        let hiddenY = step > 0 ? maxY - target.y : target.y
        let goesRight = (step > 0) != isReversed
        let hiddenX = goesRight ? maxX - target.x : target.x
        if maxY > slack, hiddenY > slack {
            target.y += CGFloat(step) * min(hiddenY, scroll.bounds.height * 0.85)
        } else if maxX > slack, hiddenX > slack {
            target.x += (goesRight ? 1 : -1) * min(hiddenX, scroll.bounds.width * 0.85)
        } else {
            return false
        }
        scroll.setContentOffset(target, animated: animated)
        return true
    }

    private func center() {
        let horizontal = max(0, (scroll.bounds.width - scroll.contentSize.width) / 2)
        let vertical = max(0, (scroll.bounds.height - scroll.contentSize.height) / 2)
        scroll.contentInset = UIEdgeInsets(top: vertical, left: horizontal, bottom: vertical, right: horizontal)
    }

    func toggleZoom(at point: CGPoint) {
        if scroll.zoomScale > 1.01 {
            scroll.setZoomScale(1, animated: true)
        } else {
            let target = convert(point, to: content)
            let size = CGSize(width: scroll.bounds.width / 2.2, height: scroll.bounds.height / 2.2)
            scroll.zoom(to: CGRect(x: target.x - size.width / 2, y: target.y - size.height / 2,
                                   width: size.width, height: size.height), animated: true)
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { isVertical ? nil : content }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { center() }
}

/// A single page: its image, a spinner while loading, and a retry button.
final class PageSlot: UIView {
    private(set) var aspect: CGFloat
    var onAspect: () -> Void = {}
    var onSize: (CGSize) -> Void = { _ in }

    private let picture = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .large)
    private let retry = UIButton(type: .system)
    private var task: Task<Void, Never>?
    private var reload: () -> Void = {}

    init(aspect: CGFloat, color: UIColor) {
        self.aspect = aspect
        super.init(frame: .zero)
        picture.contentMode = .scaleAspectFit
        spinner.color = color
        retry.titleLabel?.numberOfLines = 0
        retry.titleLabel?.textAlignment = .center
        retry.setTitleColor(color, for: .normal)
        retry.isHidden = true
        retry.addTarget(self, action: #selector(retryTapped), for: .touchUpInside)
        addSubview(picture)
        addSubview(spinner)
        addSubview(retry)
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        picture.frame = bounds
        spinner.center = CGPoint(x: bounds.midX, y: bounds.midY)
        retry.frame = CGRect(x: 20, y: bounds.midY - 100, width: max(0, bounds.width - 40), height: 200)
    }

    func load(book: Book, number: Int, images: ImageLoader) {
        isAccessibilityElement = false
        picture.isAccessibilityElement = true
        picture.accessibilityLabel = "Page \(number)"
        reload = { [weak self] in
            self?.start { try await images.page(book: book, number: number) }
        }
        reload()
    }

    private func start(_ fetch: @escaping () async throws -> UIImage) {
        retry.isHidden = true
        spinner.startAnimating()
        task?.cancel()
        task = Task { [weak self] in
            do {
                let image = try await fetch()
                guard !Task.isCancelled else { return }
                self?.finish(image)
            } catch {
                guard !Task.isCancelled else { return }
                self?.spinner.stopAnimating()
                self?.retry.setTitle(error.localizedDescription + "\n\nTap to try again.", for: .normal)
                self?.retry.isHidden = false
            }
        }
    }

    private func finish(_ image: UIImage) {
        spinner.stopAnimating()
        picture.image = image
        let real = image.size.width / max(1, image.size.height)
        // Only re-arrange when Komga had no size, or a wrong one.
        if abs(real - aspect) > 0.02 {
            aspect = real
            onAspect()
        }
        onSize(image.size)
    }

    func stop() { task?.cancel() }

    @objc private func retryTapped() { reload() }
}
