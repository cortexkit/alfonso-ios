import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Swift treats both spellings of é as equal. An ID in a reply must instead
/// match the bytes the picker selected, just as installed package IDs do.
struct CatalogProjectIdentityTests {
    private typealias Wire = CatalogProjectWire
    private let displayed = "caf\u{e9}"
    private let different = "cafe\u{301}"

    @Test func aPreviewBindsBothPacksAndTheProject() throws {
        let package = try Wire.Package(name: "@example/\(displayed)", version: "1")
        let other = try Wire.Package(name: "@example/\(different)", version: "1")
        let body = try JSONSerialization.data(withJSONObject: [
            "projectId": displayed, "affected": 0,
            "currentPack": ["name": package.name, "version": package.version],
            "targetPack": ["name": other.name, "version": other.version],
        ] as [String: Any])
        let valid = Wire.PreviewRequest(projectID: displayed, current: package, proposed: other)
        #expect(try valid.checkedPreview(from: body).count == .affected(0))
        #expect(throws: Wire.ReplyError.wrongProject) {
            try Wire.PreviewRequest(projectID: different, current: package, proposed: other).checkedPreview(from: body)
        }
        #expect(throws: Wire.ReplyError.wrongCurrentPack) {
            try Wire.PreviewRequest(projectID: displayed, current: other, proposed: other).checkedPreview(from: body)
        }
        #expect(throws: Wire.ReplyError.wrongTargetPack) {
            try Wire.PreviewRequest(projectID: displayed, current: package, proposed: package).checkedPreview(from: body)
        }
    }

    @Test func aReceiptBindsProjectKindAndInstalledVersion() throws {
        let setKind = Wire.Write(projectID: displayed, change: .setDomain(displayed), requestKey: "kind")
        func kindReply(_ project: String, _ domain: String) throws -> Data {
            try JSONSerialization.data(withJSONObject: ["projectId": project, "domain": domain, "noop": false] as [String: Any])
        }
        #expect(try !setKind.checkedReceipt(from: kindReply(displayed, displayed)).noop)
        #expect(throws: Wire.ReplyError.wrongProject) {
            try setKind.checkedReceipt(from: kindReply(different, displayed))
        }
        #expect(throws: Wire.ReplyError.wrongReceipt) {
            try setKind.checkedReceipt(from: kindReply(displayed, different))
        }
        let package = try Wire.Package(name: "@example/\(displayed)", version: displayed)
        let setPack = Wire.Write(projectID: displayed, change: .setPack(package), requestKey: "pack")
        for (name, version) in [("@example/\(different)", displayed), (package.name, different)] {
            let body = try JSONSerialization.data(withJSONObject: [
                "projectId": displayed, "state": "set", "noop": false, "pack": ["name": name, "version": version],
            ] as [String: Any])
            #expect(throws: Wire.ReplyError.wrongReceipt) { try setPack.checkedReceipt(from: body) }
        }
    }
}
