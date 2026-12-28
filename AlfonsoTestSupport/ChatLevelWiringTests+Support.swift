import Testing
import UIKit
@testable import Alfonso

@MainActor
func chatLevelControls(in root: UIView) -> [UIControl] {
    ((root as? UIControl).map { [$0] } ?? []) + root.subviews.flatMap { chatLevelControls(in: $0) }
}

func profileBytes(_ value: Int) -> Data {
    Data("""
        {"token":"u1:level-\(value)","unchanged":false,"user":{"computerSavviness":\(value)},"expertise":[]}
        """.utf8)
}
