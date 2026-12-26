import UIKit

/// Image, ImageGroup, Map and Chart: fixed frames whose size never follows
/// the picture, the map or the data. No media is decoded yet, so a frame
/// shows its placeholder (`ready` and `loading` alike, since the bytes
/// haven't arrived), or the catalog's face for held, unavailable, error and
/// over.
///
/// - Image and Map: `W·ar(aspect) + has(caption)·(4 + T(caption, footnote, W, 2))`.
/// - ImageGroup: up to two columns of slots `cw = (W − 2·(cols − 1)) / cols`
///   wide and `cw·ar` tall, 2 pt apart, then the caption as for Image.
/// - Chart: `max(120, W·ar(aspect))`, axes and legend inside the frame.
final class RichMediaFrameView: RichComponentView {
    private var symbol: String {
        switch component {
        case .map: "map"
        case .chart(let kind, _, _): kind == "bar" ? "chart.bar.xaxis" : "chart.xyaxis.line"
        default: "photo"
        }
    }

    /// The frames, in the component's own coordinates.
    static func frames(for component: RichComponent, width: CGFloat) -> (frames: [CGRect], captionTop: CGFloat?) {
        switch component {
        case .image(let aspect, _, let caption), .map(let aspect, let caption):
            let height = width * aspect
            return ([CGRect(x: 0, y: 0, width: width, height: height)], caption == nil ? nil : height + RichLayout.gapS)
        case .imageGroup(let count, let aspect, let caption):
            let columns = max(min(count, 2), 1)
            let rows = (count + 1) / 2
            let side = (width - RichLayout.gapXS * CGFloat(columns - 1)) / CGFloat(columns)
            let height = side * aspect
            let frames = (0..<count).map { index in
                CGRect(x: CGFloat(index % 2) * (side + RichLayout.gapXS), y: CGFloat(index / 2) * (height + RichLayout.gapXS), width: side, height: height)
            }
            let gridHeight = CGFloat(rows) * height + CGFloat(max(rows - 1, 0)) * RichLayout.gapXS
            return (frames, caption == nil ? nil : gridHeight + RichLayout.gapS)
        case .chart(_, let aspect, _):
            return ([CGRect(x: 0, y: 0, width: width, height: max(120, width * aspect))], nil)
        default:
            return ([], nil)
        }
    }

    override func build(in bounds: CGRect) {
        if state == .text {
            addTextForm(in: bounds)
            return
        }
        let layout = Self.frames(for: component, width: bounds.width)
        // A group's slots resolve one by one, so unavailable is drawn per
        // slot (catalog `ImageGroup.states`). Held, error and over concern
        // the whole group: one frame over the grid carries one message, so
        // it is neither repeated nor cut by the gaps between slots.
        var frames = layout.frames
        let wholeGroup = switch state {
        case .held, .over, .error: true
        default: false
        }
        if case .imageGroup = component, wholeGroup, let first = frames.first {
            frames = [frames.dropFirst().reduce(first) { $0.union($1) }]
        }
        for frame in frames {
            let slot = addBox(frame, fill: RichPalette.bubble, border: RichPalette.hairline, radius: 10)
            let local = CGRect(origin: .zero, size: frame.size).insetBy(dx: 8, dy: 8)
            if let face = face(for: state, unavailableSymbol: symbol) {
                addFace(face, in: local, container: slot)
            } else {
                let side = min(28, local.height)
                addSymbol(symbol, tone: RichPalette.inkFaint, pointSize: 20,
                          frame: CGRect(x: local.midX - side / 2, y: local.midY - side / 2, width: side, height: side), in: slot)
                    .alpha = 0.6
            }
        }
        let caption: String? = switch component {
        case .image(_, _, let caption), .imageGroup(_, _, let caption), .map(_, let caption): caption
        default: nil
        }
        if let caption, let top = layout.captionTop {
            addText(RichTextSpec(text: caption, style: .footnote, maxLines: 2, tone: RichPalette.inkSoft),
                    frame: CGRect(x: 0, y: top, width: bounds.width, height: max(bounds.height - top, 0)))
        }
    }
}
