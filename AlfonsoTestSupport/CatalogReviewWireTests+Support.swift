import Foundation
import SubcFed
import Testing
@testable import Alfonso

struct HistoricalFlowUpdateCase: Hashable, Sendable, CustomStringConvertible {
    let file: String
    let name: String

    var description: String { "\(file):\(name)" }

    static let package = "@example/flow-board-tidy"
    static let all: [Self] = [
        .init(file: "dependency-flow-update.json", name: "prepare-flow-patch"),
        .init(file: "in-use.json", name: "app-prepare-two-users"),
        .init(file: "in-use.json", name: "phone-prepare-two-users"),
        .init(file: "in-use.json", name: "app-prepare-clipped-users"),
        .init(file: "in-use.json", name: "phone-prepare-clipped-users"),
        .init(file: "phone.json", name: "phone-prepare-board-tidy-update"),
        .init(file: "sections.json", name: "app-update-with-picks"),
        .init(file: "sections.json", name: "phone-update-with-picks"),
        .init(file: "states.json", name: "prepare-update"),
        .init(file: "states.json", name: "replace-update"),
    ]
}

enum CatalogReviewFixtureBody {
    /// Old flow update recordings have no access comparison. Tests of later
    /// approval steps can supply a comparison in memory without editing the recording.
    static func withUnchangedFlowAccess(_ body: Data) throws -> Data {
        try replacingFlowAccess(in: body, with: ["wider": false, "growth": [], "clears_values": false])
    }

    static func replacingFlowAccess(in body: Data, with access: [String: Any]) throws -> Data {
        var object = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        var sections = try #require(object["sections"] as? [[String: Any]])
        let index = try #require(sections.firstIndex { $0["module_id"] as? String == "basal" })
        var facts = try #require(sections[index]["facts"] as? [[String: Any]])
        try #require(facts.count == 1)
        var flow = try #require(facts[0]["flow"] as? [String: Any])
        var update = try #require(flow["update"] as? [String: Any])
        update["access"] = access
        flow["update"] = update
        facts[0]["flow"] = flow
        sections[index]["facts"] = facts
        object["sections"] = sections
        return try JSONSerialization.data(withJSONObject: object)
    }

    // Desktop apply recordings exercise the same receipt format. Decode their
    // replies as the phone receives them, without registering a Desktop route.
    static func decode(_ frame: Data, method: String) throws -> Data {
        let reader = method == "catalog.review_apply" ? FedOperation.catalogReviewApplyChecked.rawValue : method
        return try FedManagementClient.decodeReply(body: frame, method: reader)
    }

    /// The recorder replaced some digests with markers. For model tests only,
    /// derive a valid digest from each marker without altering a pinned frame.
    static func restoringDigest(in body: Data) throws -> Data {
        var object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let prefix = "<review-digest-"
        guard let marker = object["review_digest"] as? String, marker.hasPrefix(prefix), marker.hasSuffix(">"),
              let index = UInt64(marker.dropFirst(prefix.count).dropLast()), marker == "\(prefix)\(index)>"
        else { return body }
        let hex = String(index, radix: 16)
        object["review_digest"] = String(repeating: "0", count: 64 - hex.count) + hex
        return try JSONSerialization.data(withJSONObject: object)
    }
}
