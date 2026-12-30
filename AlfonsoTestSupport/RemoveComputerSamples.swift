import Foundation
import SignedKit
import Testing
@testable import Alfonso

enum RemoveComputerSamples {
    static let laptop = "7b0d47d93427f8311160781c7c733fd89f88970aef490d8aa0ee19a4cb8a1b14"
    static let app = "e5cde2019dc0b3e464d3d8e12952426e0acca21beabd1e499fb0265bd1e9614d"
    static let actor = "ffc951aa6f2fa03096d1d1b579735b2f6f84019fe2f617aa65ff3d68705f2527"
    static let account = "01K00000000000000000000D01"
    static let keyID = "01R0JWVT40DTP6SJBWNM2CKZVJ"
    static let name = "Anna’s laptop"

    struct Row: Decodable, Sendable {
        struct Request: Decodable, Sendable {
            let path: String
            let method: String
            let headers: [String: String]
            let body: String?

            var token: String { String((headers["Authorization"] ?? "").dropFirst("Bearer ".count)) }
        }

        struct Reply: Decodable, Sendable {
            let status: UInt16
            var headers: [String: String]
            var body: String

            var came: RemovalRules.Came {
                let headers = (RemovalRules.routes?.headers ?? []).compactMap { name in
                    self.headers[name.lowercased()].map { (name, $0) }
                }
                return .reply(status: status, body: Data(body.utf8), headers: Dictionary(uniqueKeysWithValues: headers))
            }
        }

        let name: String
        let request: Request
        let reply: Reply

        func target() throws -> String {
            let body = try #require(request.body)
            let object = try JSONDecoder().decode([String: String].self, from: Data(body.utf8))
            return try #require(object["target_device_id"])
        }
    }

    private struct Book: Decodable { let cases: [Row] }

    static func row(_ name: String) throws -> Row {
        let url = TestFolders.fixtures.appendingPathComponent("removals-other-v1/routes.json")
        let book = try JSONDecoder().decode(Book.self, from: Data(contentsOf: url))
        return try #require(book.cases.first { $0.name == name })
    }
}
