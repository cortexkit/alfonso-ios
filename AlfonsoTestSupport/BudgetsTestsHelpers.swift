import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

@MainActor
enum BudgetsTestsHelpers {
    static func fixtures(_ set: String) -> URL {
        TestFolders.fixtures.appendingPathComponent("\(set)")
    }

    static func sample(_ set: String, _ name: String) throws -> Data {
        try Data(contentsOf: fixtures(set).appendingPathComponent("\(name).json"))
    }
}
