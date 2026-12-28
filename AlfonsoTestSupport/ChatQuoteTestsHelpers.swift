import Foundation
import Testing
import UIKit
@testable import Alfonso

@MainActor
enum ChatQuoteTestsHelpers {
    static func views<T: UIView>(_ type: T.Type, in root: UIView) -> [T] {
        (root as? T).map { [$0] } ?? root.subviews.flatMap { views(type, in: $0) }
    }
}
