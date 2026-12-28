import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

@MainActor
enum ConfigurationModelTestsHelpers {
    typealias Wire = ConfigurationWire

    static func makeModel(_ host: ConfigurationTestHost, snapshot: Wire.Snapshot? = nil) -> ConfigurationModel {
        ConfigurationModel(client: .init(management: host),
                           agent: .init(id: "agent_00000002", name: "CORAL", persona: "SWE head", computer: "home-mac", elsewhere: false),
                           snapshot: snapshot)
    }

    static func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }

    /// Activates a tab of the page's tab item the way a tap does.
    static func tapTab(_ title: String, in page: UIViewController) throws {
        page.view.layoutIfNeeded()
        let strip = try #require(descendants(page.view).compactMap { $0 as? ConfigurationTabStrip }.first)
        let button = try #require(descendants(strip).compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == title },
                                  "No \(title) tab")
        button.sendActions(for: .touchUpInside)
    }
}
