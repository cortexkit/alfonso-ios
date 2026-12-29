import Foundation
import SubcFed
import Testing
@testable import Alfonso

enum CatalogReviewWireTestsHelpers {
    typealias Inventory = CatalogReviewFixtureInventory

    struct Recording: Decodable, Sendable {
        let name: String
        let request: String
        let reply: String
        let outcome: String

        private enum CodingKeys: String, CodingKey {
            case name = "case", request = "request_bytes", reply = "reply_bytes", outcome
        }

        var method: String {
            get throws { try #require(try CatalogReviewWireTestsHelpers.object(Data(request.utf8))["method"] as? String) }
        }

        var params: [String: Any] {
            get throws { try #require(try CatalogReviewWireTestsHelpers.object(Data(request.utf8))["params"] as? [String: Any]) }
        }

        var frame: Data { Data(reply.utf8) }

        func phoneRequest(restoreDigest: Bool = true) throws -> [String: FedJSONValue] {
            let decoder = JSONDecoder()
            var frame = try decoder.decode([String: FedJSONValue].self, from: Data(request.utf8))
            guard case let .object(served) = frame["params"] else { throw Unexpected.recording }
            var params = served.dictionary
            let operation = try FedOperation(rawValue: method)
            // Older captures omit the declaration or name fewer forms. Even when replaying
            // their replies, require the current phone to send all that it reads and match
            // every other parameter.
            if operation == .catalogReviewPrepare || operation == .catalogReviewGet {
                params["accepts"] = .array(["picks.packages", "picks.grant", "flow.growth_text", "package.changelog"].map { .string($0) })
            }
            if restoreDigest, params["review_digest"] != nil {
                let encoded = try JSONEncoder().encode(params)
                params = try decoder.decode([String: FedJSONValue].self, from: CatalogReviewFixtureBody.restoringDigest(in: encoded))
            }
            frame["params"] = .object(FedJSONObject(params))
            return frame
        }

        func body() throws -> Data {
            try CatalogReviewFixtureBody.decode(frame, method: method)
        }

        func reviewBody() throws -> Data { try CatalogReviewFixtureBody.restoringDigest(in: body()) }

        func review() throws -> CatalogReview { try CatalogReview.decode(reviewBody()) }

        func refusal() throws -> CatalogReviewRefusal {
            do {
                _ = try body()
            } catch {
                return try #require(CatalogReviewRefusal(error))
            }
            Issue.record("Expected refusal in \(name)")
            throw Unexpected.recording
        }
    }

    enum Unexpected: Error { case recording }

    static func cases(in file: String) throws -> [Recording] {
        let data = try Data(contentsOf: Inventory.reviewDirectory.appendingPathComponent(file))
        return try JSONDecoder().decode([Recording].self, from: data)
    }

    static func recording(_ file: String, _ name: String) throws -> Recording {
        try #require(try cases(in: file).first { $0.name == name })
    }

    static func object(_ data: Data) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    /// Keep the provider's facts intact. The surrounding Catalog review is
    /// derived from a recorded reply to the phone. No approval is submitted.
    static func providerReview(_ example: String, fixtureSet: String = "plugin-review-v2") throws -> [String: Any] {
        typealias Object = [String: Any]
        let url = Inventory.fixturesDirectory.appendingPathComponent("\(fixtureSet)/\(example).json")
        let reply = try object(Data(contentsOf: url))
        let result = try #require(reply["result"] as? Object)
        let facts = try #require(result["facts"] as? [Object])
        try #require(facts.count == 1)
        let fact = facts[0]
        let name = try #require(fact["package"] as? String)
        let version = try #require(fact["version"] as? String)
        let update = fact["update"] as? Object
        let template = update == nil ? "phone-plugin-reviewed-zero" : "phone-plugin-update-url"
        var body = try object(recording("sections.json", template).reviewBody())
        var packages = try #require(body["packages"] as? [Object])
        var subject = try #require(body["subject"] as? Object)
        var sections = try #require(body["sections"] as? [Object])
        try #require(packages.count == 1 && sections.count == 1)
        let title = (fact["connector"] as? Object)?["name"] as? String ?? "Google Mail"
        subject["name"] = name
        subject["title"] = title
        subject["version"] = version
        subject["summary"] = ""
        packages[0]["name"] = name
        packages[0]["version"] = version
        packages[0]["summary"] = ""
        if let fromVersion = update?["from_version"] { packages[0]["from_version"] = fromVersion }
        sections[0]["facts"] = facts
        body["packages"] = packages
        body["subject"] = subject
        body["sections"] = sections
        body["change"] = [update == nil ? "add" : "update": ["name": name, "version": version]]
        if let update {
            var detail = try #require(body["update"] as? Object)
            var rows = try #require(detail["rows"] as? [Object])
            try #require(rows.count == 1)
            let fromVersion = try #require(update["from_version"] as? String)
            var from = try #require(rows[0]["from"] as? Object)
            from["version"] = fromVersion
            var to = try #require(rows[0]["to"] as? Object)
            to["version"] = version
            rows[0]["package"] = name
            rows[0]["from"] = from
            rows[0]["to"] = to
            detail["rows"] = rows
            detail["package"] = name
            body["update"] = detail
        }
        let needs = try #require(fact["needs"] as? [Object])
        if !needs.isEmpty {
            body["needs"] = needs.map { $0.merging(["package": name, "version": version, "consumer": "plexus",
                                                     "connect_ref": "test-connection"]) { original, _ in original } }
        }
        return body
    }

    static func actionValue(_ risk: String, asksFirst: Bool, targets: [String] = [], title: String? = nil) -> [String: Any] {
        var value: [String: Any] = ["risk": risk, "ask_first": asksFirst, "targets": targets]
        if let title { value["title"] = title }
        return value
    }

    // Change only the action rows of a complete review so a refusal can't be
    // explained by a missing connector, package version or install target.
    static func changeExample(_ rows: [[String: Any]]) throws -> [String: Any] {
        let body = try providerReview("update-action-rows")
        return try #require(try replacing(body, at: ["sections", "0", "facts", "0", "update", "rows"], with: rows))
    }

    static func sameProviderChange() throws -> [String: Any] {
        let review = try providerReview("update-sign-in-changed")
        return try #require(try replacing(review, at: ["sections", "0", "facts", "0", "update", "rows", "0", "before"],
                                          with: ["provider": "mcp", "resource": "https://mcp.linear.app/mcp"]))
    }

    static func refusal(frame: [String: Any], method: String) throws -> CatalogReviewRefusal {
        let data = try JSONSerialization.data(withJSONObject: frame)
        do {
            _ = try CatalogReviewFixtureBody.decode(data, method: method)
        } catch {
            return try #require(CatalogReviewRefusal(error))
        }
        Issue.record("Expected derived refusal")
        throw Unexpected.recording
    }

    /// Walks a known fixture path only. A stale test path fails before decoding.
    static func replacing(_ raw: Any, at path: [String], with value: Any?) throws -> [String: Any]? {
        func edit(_ raw: Any?, _ path: ArraySlice<String>) throws -> Any? {
            guard let key = path.first else { return value }
            if var object = raw as? [String: Any] {
                if value == nil && path.count == 1 { try #require(object[key] != nil) }
                object[key] = try edit(object[key], path.dropFirst())
                return object
            }
            if var array = raw as? [Any], let index = Int(key), array.indices.contains(index) {
                array[index] = try #require(try edit(array[index], path.dropFirst()))
                return array
            }
            Issue.record("Missing derived fixture path: \(path)")
            throw Unexpected.recording
        }
        return try edit(raw, path[...]) as? [String: Any]
    }
}
