import CryptoKit
import Foundation
import Security
import SubcFed
import Testing
import UIKit
@testable import Alfonso

enum AccountDeletionVectors {
    struct Corpus: Decodable { let cases: [Sample] }
    struct Sample: Decodable {
        struct Request: Decodable {
            let method: String
            let path: String
            let body: String?
            let headers: [String: String]
        }
        struct Reply: Decodable {
            let status: Int
            let body: String
            let headers: [String: String]
            var data: Data { Data(body.utf8) }
        }
        let name: String
        let request: Request?
        let reply: Reply?
        let body: String?
        let signingPublicKey: String?

        func http() throws -> EnrollFlowSamples.Case {
            let request = try #require(request)
            let reply = try #require(reply)
            return .init(name: name, method: request.method, path: request.path,
                         authorization: request.headers["Authorization"] ?? request.headers["authorization"],
                         requestBody: request.body, status: reply.status, headers: reply.headers, body: reply.data)
        }
    }

    static func sample(_ name: String, from service: String = "rendezvous") throws -> Sample {
        let folder = TestFolders.fixtures.appendingPathComponent("account-deletion-v1")
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let vectors = try decoder.decode(Corpus.self, from: Data(contentsOf: folder.appendingPathComponent("\(service).json")))
        return try #require(vectors.cases.first { $0.name == name })
    }

    static func client(gate: AccountDeletionGate, cases: [EnrollFlowSamples.Case]) -> (AccountClient, String) {
        let host = EnrollFlowStub.newHost()
        let url = URL(string: "https://\(host)")!
        EnrollFlowStub.script(host, cases)
        var client = AccountClient(accountBaseURL: url, rendezvousBaseURL: url, session: EnrollFlowStub.session(), deletionGate: gate)
        client.keyProof = .testing(client.preferences)
        return (client, host)
    }

    static func gate() throws -> AccountDeletionGate {
        AccountDeletionGate(defaults: try #require(UserDefaults(suiteName: "account-deletion-\(UUID())")))
    }
}
