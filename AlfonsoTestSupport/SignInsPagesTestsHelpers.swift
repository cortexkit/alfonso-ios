import Foundation
import Testing
import UIKit
@testable import Alfonso
import SubcFed

@MainActor
enum SignInsPagesTestsHelpers {
    static let work = SignInsComputer(key: String(repeating: "11", count: 32), name: "Work MacBook")

    static let home = SignInsComputer(key: String(repeating: "22", count: 32), name: "Home iMac",
                                      memberID: "fed-computer:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
}
