import AuthenticationServices
import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

@MainActor
enum PhoneSignInPageTestsHelpers {
    enum Refusal: CaseIterable { case mismatch, pinnedUnconfirmed, unpinnedUnconfirmed, unreadable }
}
