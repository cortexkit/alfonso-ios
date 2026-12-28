import Foundation
import MermaidKit
import SubcChatAskSupport
import Testing
import UIKit
@testable import Alfonso

@MainActor
enum AskDiagramTestsHelpers {
    static func descendants<V: UIView>(_ type: V.Type, in view: UIView) -> [V] {
        let own = (view as? V).map { [$0] } ?? []
        return own + view.subviews.flatMap { descendants(type, in: $0) }
    }
}
