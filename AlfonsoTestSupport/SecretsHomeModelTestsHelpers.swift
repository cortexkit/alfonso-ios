import Foundation
import Observation
import Testing
import XCTest
@testable import Alfonso

@MainActor
enum SecretsHomeModelTestsHelpers {
    static let listWithOneGrant = #"{"secrets":[{"name":"github","kind":"agent_api_key","incarnation":"0123456789abcdef0123456789abcdef","state":"active","host":"api.github.com","location":"authorization_bearer","grants":[{"grant_id":"01HF7YB0000000000000000001","scope":{"owner":"reserved:prefrontal","kind":"head","ref":"H"},"coverage":"scope","duration":"permanent"}]}]}"#
}
