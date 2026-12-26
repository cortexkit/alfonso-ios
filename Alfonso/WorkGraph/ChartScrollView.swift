import UIKit

/// A chart opens at its opening position and keeps the reader's location
/// and zoom as a live run adds steps.
final class ChartScrollView: UIScrollView, UIScrollViewDelegate {
    private static let smallestZoom: CGFloat = 0.25
    private static let openingZoomFloor: CGFloat = 0.65
    weak var chart: UIView?
    var viewportDidChange: ((CGRect) -> Void)?
    /// Horizontal point, in canvas coordinates, the opening position centres on.
    var openCentredOn: CGFloat = 0
    /// Step card frame in canvas coordinates for the opening position, or nil
    /// to open at the top. Ignored once the reader has moved the page.
    var openingTargetFrame: CGRect?
    var willBeginDragging: (() -> Void)?
    var didEndScrollingAnimation: (() -> Void)?
    /// Set once the reader drags, pinches, double-taps or otherwise scrolls or
    /// zooms the chart, before or after the first graph arrives.
    private(set) var readerHasMoved = false
    /// The chart's size at reading size. A change keeps the zoom and the
    /// point at the middle of the screen.
    var chartSize: CGSize = .zero {
        didSet { resizeChart(from: oldValue) }
    }
    private var opened = false
    private var programmaticAdjustment = false

    init(chart: UIView) {
        super.init(frame: .zero)
        delegate = self
        maximumZoomScale = 2
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        addSubview(chart)
        self.chart = chart
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
    }

    required init?(coder: NSCoder) { nil }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { chart }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        readerHasMoved = true
        willBeginDragging?()
    }

    func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
        readerHasMoved = true
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        notifyViewportChange()
        didEndScrollingAnimation?()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if !programmaticAdjustment { readerHasMoved = true }
        setNeedsLayout()
        notifyViewportChange()
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        if !programmaticAdjustment { readerHasMoved = true }
        centreWhenNarrow()
        setNeedsLayout()
        notifyViewportChange()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, chartSize.width > 0 else { return }
        if !opened {
            opened = true
            applyingProgrammaticAdjustment {
                updateZoomRange()
                let zoom = Self.openingZoom(chartWidth: chartSize.width, screenWidth: bounds.width)
                setZoomScale(zoom, animated: false)
                centreWhenNarrow()
                let x = openCentredOn * zoom - bounds.width / 2
                let baseOffset = CGPoint(x: min(max(x, -contentInset.left), maxOffsetX), y: -contentInset.top)
                contentOffset = WorkGraphOpening.contentOffset(
                    for: readerHasMoved ? nil : openingTargetFrame, viewportSize: bounds.size, zoom: zoom,
                    contentSize: contentSize, insets: contentInset, baseOffset: baseOffset)
            }
        }
        applyingProgrammaticAdjustment {
            updateZoomRange()
            centreWhenNarrow()
        }
        notifyViewportChange()
    }

    private func notifyViewportChange() {
        guard let chart, let viewportDidChange, bounds.width > 0, bounds.height > 0 else { return }
        viewportDidChange(chart.convert(bounds, from: self))
    }

    private func applyingProgrammaticAdjustment(_ body: () -> Void) {
        let previous = programmaticAdjustment
        programmaticAdjustment = true
        defer { programmaticAdjustment = previous }
        body()
    }

    /// The zoom a chart opens at: its whole width when that keeps the cards
    /// at `openingZoomFloor` or larger, else that floor; never above reading
    /// size.
    static func openingZoom(chartWidth: CGFloat, screenWidth: CGFloat) -> CGFloat {
        guard chartWidth > 0 else { return 1 }
        return min(1, max(screenWidth / chartWidth, openingZoomFloor))
    }

    @objc func doubleTapped(_ tap: UITapGestureRecognizer) {
        guard let chart else { return }
        readerHasMoved = true
        toggleZoom(at: tap.location(in: chart))
    }

    /// Zooms out as far as pinching can (the whole width, or a quarter of
    /// reading size for a chart wider than four screens) when zoomed in at
    /// all, and back to reading size around the tapped point when already
    /// zoomed out.
    /// `point` is in the chart's own coordinates, at reading size.
    func toggleZoom(at point: CGPoint, animated: Bool = true) {
        if zoomScale > minimumZoomScale + 0.01 {
            setZoomScale(minimumZoomScale, animated: animated)
            return
        }
        zoom(to: CGRect(x: point.x - bounds.width / 2, y: point.y - bounds.height / 2,
                        width: bounds.width, height: bounds.height), animated: animated)
    }

    /// Centres the chart across the screen while it is narrower than it.
    func centreWhenNarrow() {
        let side = max(0, (bounds.width - contentSize.width) / 2)
        if contentInset.left != side || contentInset.right != side {
            contentInset = UIEdgeInsets(top: contentInset.top, left: side, bottom: contentInset.bottom, right: side)
        }
    }

    private var maxOffsetX: CGFloat { max(contentSize.width - bounds.width, 0) }

    private func updateZoomRange() {
        let fit = chartSize.width > 0 ? bounds.width / chartSize.width : 1
        minimumZoomScale = min(1, max(fit, Self.smallestZoom))
    }

    private func resizeChart(from old: CGSize) {
        guard let chart else { return }
        applyingProgrammaticAdjustment {
            let zoom = zoomScale
            // The point in the chart at the middle of the screen, to keep there.
            let middle = CGPoint(
                x: (contentOffset.x + bounds.width / 2) / max(zoom, 0.001),
                y: (contentOffset.y + bounds.height / 2) / max(zoom, 0.001))
            chart.transform = .identity
            chart.frame = CGRect(origin: .zero, size: chartSize)
            chart.transform = CGAffineTransform(scaleX: zoom, y: zoom)
            chart.frame.origin = .zero
            contentSize = CGSize(width: chartSize.width * zoom, height: chartSize.height * zoom)
            guard opened, old != .zero else { return }
            updateZoomRange()
            centreWhenNarrow()
            let x = middle.x * zoom - bounds.width / 2
            let y = middle.y * zoom - bounds.height / 2
            contentOffset = CGPoint(
                x: min(max(x, -contentInset.left), maxOffsetX),
                y: min(max(y, -contentInset.top), max(contentSize.height - bounds.height, 0)))
        }
    }
}
