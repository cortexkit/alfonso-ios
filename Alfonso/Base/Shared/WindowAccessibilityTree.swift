#if DEBUG
import UIKit

@MainActor
package enum WindowAccessibilityTree {
    package static func contains(label: String, in window: UIWindow) -> Bool {
        walk(window) { $0.accessibilityLabel == label }
    }

    package static func elements(in window: UIWindow) -> [NSObject] {
        var elements: [NSObject] = []
        _ = walk(window) {
            elements.append($0)
            return false
        }
        return elements
    }

    private static func walk(_ root: NSObject, until match: (NSObject) -> Bool) -> Bool {
        // Hold the visited elements strongly for the duration of the walk:
        // containers can vend transient virtual objects instead of views.
        var visited: Set<ObjectIdentifier> = []
        var retained: [NSObject] = []
        var leafCount = 0
        func visit(_ node: NSObject) -> Bool {
            guard visible(node), visited.insert(ObjectIdentifier(node)).inserted else { return false }
            retained.append(node)
            if node.isAccessibilityElement {
                leafCount += 1
                return match(node)
            }
            let children: [NSObject]
            if let explicit = node.accessibilityElements {
                children = explicit.compactMap { $0 as? NSObject }
            } else {
                let count = node.accessibilityElementCount()
                if count > 0 && count != NSNotFound {
                    children = (0..<count).compactMap { node.accessibilityElement(at: $0) as? NSObject }
                } else {
                    children = (node as? UIView)?.subviews ?? []
                }
            }
            for modal in children.reversed() where visible(modal) && modal.accessibilityViewIsModal {
                let leavesBeforeModal = leafCount
                if visit(modal) { return true }
                // A sheet's dimming view can also mark itself modal. It has
                // no accessible content and must not hide the sheet itself.
                if leafCount > leavesBeforeModal { return false }
            }
            return children.contains(where: visit)
        }
        return visit(root)
    }

    private static func visible(_ node: NSObject) -> Bool {
        guard !node.accessibilityElementsHidden else { return false }
        guard let view = node as? UIView else { return true }
        return !view.isHidden && view.alpha > 0.01
    }
}
#endif
