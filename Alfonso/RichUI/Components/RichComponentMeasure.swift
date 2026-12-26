import UIKit

/// One component's box as the language library measured it: its size and
/// the state the library saw. Views are laid out at exactly this size.
struct RichMeasuredBox: Equatable, Sendable {
    var size: CGSize
    var state: RichComponentState
}

/// Builds the layout context the library measures under and reads the box
/// it reports back. The measuring itself happens on the engine's workers.
enum RichComponentMeasure {
    /// A transcript row: the catalog's `row` placement with the fixed
    /// content size category of the phone's style table.
    static func layoutJSON(width: CGFloat, network: RichNetwork) -> String {
        "{\"width\":\"\(decimal(width))\",\"content_size_category\":\"\(RichTextStyleTable.contentSizeCategory)\",\"network\":\"\(network.rawValue)\",\"placement\":\"row\"}"
    }

    /// A width as the canonical decimal the library expects: no exponent,
    /// no trailing zeros, at most six places.
    static func decimal(_ value: CGFloat) -> String {
        var text = String(format: "%.6f", Double(value))
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }

    /// The box of the measured tree's first block (path `/0`), or nil when
    /// the library deferred to the prose measurer or answered with
    /// something this app can't read.
    static func box(from response: String) -> RichMeasuredBox? {
        guard let json = RichJSON.parse(response),
              let boxes = json["boxes"]?.array,
              let box = boxes.first(where: { $0["path"]?.string == "/0" }),
              let width = box["width"]?.string.flatMap(Double.init),
              let height = box["height"]?.string.flatMap(Double.init)
        else { return nil }
        let state: RichComponentState
        switch box["state"] {
        case .string("ready")?: state = .ready
        case .string("loading")?: state = .loading
        case .string("held")?: state = .held
        case .string("unavailable")?: state = .unavailable
        case let value? where value["error"]?.string != nil: state = .error(code: value["error"]?.string ?? "")
        default: return nil
        }
        return RichMeasuredBox(size: CGSize(width: width, height: height), state: state)
    }
}

extension OccipitalEngine {
    /// Measures one component of `tree` (tree JSON) at `path`, a JSON array
    /// of child indices, as a one-block tree. Error cells and reference
    /// chips are not component nodes to the library, so a tree whose only
    /// block is one of those is measured whole instead.
    func measureComponent(
        tree: String, path: String = "[0]", width: CGFloat, network: RichNetwork
    ) async -> RichMeasuredBox? {
        let layout = RichComponentMeasure.layoutJSON(width: width, network: network)
        let wholeTree = path == "[0]" && RichJSON.parse(tree)?["k"]?.array?.first.map { $0["e"] != nil || $0["r"] != nil } == true
        let request: OccipitalRequest = wholeTree
            ? .measureTree(tree: tree, layout: layout)
            : .measureBlock(tree: tree, path: path, layout: layout)
        let execution = await prepare(request)
        guard execution.legacyReason == nil, let response = execution.calls.first?.response else { return nil }
        return RichComponentMeasure.box(from: response)
    }
}
