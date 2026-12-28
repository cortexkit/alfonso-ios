import Foundation
import SignedKit
import SubcFed
import Testing
import UIKit
@testable import Alfonso

/// Reasons from a part of CortexKit, for the tests of the views that show them.
enum TroubleSamples {
    static let signInEnded = #"{"code":"sign_in_ended","group":"sign_in","values":{"provider":{"id":"claude"}}}"#
    static let providerFault = #"{"code":"provider_has_a_fault","group":"provider","values":{"provider":{"id":"claude"}}}"#
    /// A code of a later version, so only the words of its group are there.
    static let unknown = #"{"code":"plan_on_hold","group":"provider","values":{"provider":{"id":"claude"}}}"#
    static let vaultCommand = #"{"module":"claustrum","code":"grant_revocations_pending","group":"internal"}"#
    static let quoted = #"{"code":"reset_refused","group":"provider","started":"unknown","values":{"provider":{"id":"claude"},"said":{"text":"Card expired","from":"Anthropic"}}}"#

    static func causes(_ list: String...) -> Trouble.Causes {
        Trouble.Causes(object: Data(#"{"causes":[\#(list.joined(separator: ","))]}"#.utf8))
    }

    static func trouble(_ list: String..., on computer: String? = "studio", changes: Bool = false, languages: [String] = ["en"]) throws -> Trouble {
        let causes = Trouble.Causes(object: Data(#"{"causes":[\#(list.joined(separator: ","))]}"#.utf8))
        return try #require(Trouble(causes, module: "insula", on: computer, changes: changes, languages: languages))
    }
}

/// The page's own sentence, so that a test can write down what a page says without a reason.
extension TroubleNote: ExpressibleByStringLiteral {
    public init(stringLiteral text: String) { self.init(text) }
}
