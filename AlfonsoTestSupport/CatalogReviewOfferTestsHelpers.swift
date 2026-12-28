import Foundation
import SubcFed
import Testing
@testable import Alfonso

@MainActor
enum CatalogReviewOfferTestsHelpers {
    typealias Reader = CatalogReviewOffer.Reader

    static let flow = CatalogPackageID(kind: "flow", name: "@example/flow-board-tidy")

    static func offer(_ browse: CatalogBrowseResult, _ readers: [Reader], package: CatalogPackageID = flow,
                              barrier: CatalogReviewRefreshBarrier? = nil) -> CatalogReviewOffer? {
        CatalogReviewOffer.select(package: package, browse: browse, readers: readers, barrier: barrier)
    }

    static func browse(package: CatalogPackageID = flow, version: String = "2.0.0", includeRow: Bool = true,
                               state: CatalogBrowseWalkState = .complete, stale: Bool = false) throws -> CatalogBrowseResult {
        let row: [String: Any] = ["kind": package.kind, "name": package.name, "latest_version": version]
        let data = try JSONSerialization.data(withJSONObject: ["schema": "ck-catalog-browse/v1", "packages": includeRow ? [row] : []])
        let page = try CatalogBrowseDecoder.decode(data)
        return .init(packages: page.packages, state: state, isStale: stale)
    }

    static func offering(_ version: String, on row: [String: Any]) -> [String: Any] {
        row.merging(["update": ["version": version]]) { _, offer in offer }
    }

    // Older recorded inventories predate update checks. Add the offer for the
    // exact package under test without changing the recorded installed version.
    static func addingUpdateOffer(to decodedBody: Data, for package: CatalogPackageID, version: String) throws -> Data {
        var object = try #require(JSONSerialization.jsonObject(with: decodedBody) as? [String: Any])
        var rows = try #require(object["packages"] as? [[String: Any]])
        let matches = rows.indices.filter {
            rows[$0]["kind"] as? String == package.kind && rows[$0]["name"] as? String == package.name
                && CatalogJSON.bool(rows[$0]["pinned"]) == true
        }
        try #require(matches.count == 1)
        let index = try #require(matches.first)
        rows[index] = offering(version, on: rows[index])
        object["packages"] = rows
        object["updates"] = ["complete": true, "checkedAtMs": 700]
        return try JSONSerialization.data(withJSONObject: object)
    }
}
