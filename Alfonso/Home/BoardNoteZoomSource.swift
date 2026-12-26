import UIKit

/// The route and the note that opened it. No cell is retained across transitions;
/// the originating page resolves its current row each time UIKit asks.
@MainActor
struct BoardNoteZoomSource {
    let route: RootRoute
    let visibleView: () -> UIView?

    init?(item: AgentPagePresentation.NeedsYouItem, visibleView: @escaping () -> UIView?) {
        switch item.source {
        case let .ask(id): route = .ask(AskRoute(requestID: id))
        case let .consent(id): route = .elicitation(ElicitationRoute(elicitationID: id))
        case .unreadable: return nil
        }
        self.visibleView = visibleView
    }

    static func contentView(in collection: UICollectionView, at index: IndexPath) -> UIView? {
        guard collection.indexPathsForVisibleItems.contains(index),
              let cell = collection.cellForItem(at: index), let window = cell.window else { return nil }
        let content = cell.contentView
        var visible = content.convert(content.bounds, to: window)
        var ancestor: UIView? = content
        while let view = ancestor, view !== window {
            guard !view.isHidden, view.alpha > 0.01 else { return nil }
            if view.clipsToBounds { visible = visible.intersection(view.convert(view.bounds, to: window)) }
            ancestor = view.superview
        }
        return visible.intersects(window.bounds) ? content : nil
    }
}
