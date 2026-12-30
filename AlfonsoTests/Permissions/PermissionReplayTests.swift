import Foundation
import SignedKit
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct PermissionReplayTests {
    private typealias Object = [String: Any]
    private typealias Rules = PermissionRules
    private static let computer = "replay-desk"
    private static let computerName = "Linden"

    private struct Recording {
        let name: String
        let body: Object
        let time: Date
        let since: String?
        let refused: String?

        var end: Rules.ReadEnd {
            get throws {
                if let refused { return .refused(code: refused) }
                return .answer(body: try JSONSerialization.data(withJSONObject: body))
            }
        }
    }

    @Test func recordedListAllAnswersReachTheRosterAndEveryHolderPage() async throws {
        let records = try recordings()
        #expect(records.count >= 155, "The fixture scan missed recorded answers")
        let namedMalformed = ["served-list-malformed.json", "served-list-replies-malformed.json",
                              "served-list-kept-malformed-confirmation-paired-phone.json",
                              "served-list-kept-malformed-confirmation-paired-desktop.json",
                              "served-list-kept-malformed-confirmation-local-desktop.json"]
        for sample in records {
            let time = sample.time
            let hands = PretendPermissions([Self.computer: try sample.end], now: time)
            let driver = PermissionDriver(computers: [.init(id: Self.computer, name: Self.computerName)], hands: hands, now: { time })
            var before: [Rules.Row]?
            if sample.body["unchanged"] as? Bool == true {
                // This reply can only answer a read about its version. Use its recorded full list when present.
                let version = try #require(sample.since, "\(sample.name)")
                let seed = records.first { $0.body["version"] as? String == version && $0.body["modules"] is [Object] }
                let row = PretendPermissions.row("read-notes", "Read notes", of: "linden", at: sample.time)
                let original = try seed?.end ?? PretendPermissions.list([row], version: version)
                hands.change { $0.lists[Self.computer] = original }
                await driver.readForTest()
                before = try holderRows(driver, name: sample.name)
                let reply = try sample.end
                hands.change { $0.lists[Self.computer] = reply }
            }
            await driver.readForTest()
            #expect(hands.said.reads == Array(repeating: Self.computer, count: before == nil ? 1 : 2), "\(sample.name)")
            let malformed = namedMalformed.contains { sample.name.contains($0) }
            if !malformed { #expect(hands.said.unexpected == 0, "\(sample.name)") }
            let rows = try holderRows(driver, name: sample.name)
            if let before {
                #expect(rows.map(\.key) == before.map(\.key), "\(sample.name) lost the old list")
                continue
            }
            // The samples are for a single computer. Each distinct service/id pair is one listed row,
            // including the remembered rows of a service that is not answering.
            let modules = sample.body["modules"] as? [Object] ?? []
            let listed = modules.flatMap { module -> [Object] in
                let source = module["status"] as? String == "unreachable" ? module["last_read"] as? Object : module
                return source?["grants"] as? [Object] ?? []
            }
            let ids = Set(listed.compactMap { row -> String? in
                guard let module = row["module"] as? String, let id = row["id"] as? String else { return nil }
                return "\(module)/\(id)"
            })
            if !malformed { #expect(rows.count == ids.count, "\(sample.name): \(ids.sorted())") }
            let found = try #require(driver.search(Self.computerName), "\(sample.name)")
            #expect(Set(found.groups.flatMap(\.rows).map(\.key)) == Set(rows.map(\.key)), "\(sample.name)")
        }
    }

    private func holderRows(_ driver: PermissionDriver, name: String) throws -> [Rules.Row] {
        let page = try #require(driver.page(), "\(name)")
        return try page.holders.flatMap { holder in
            let detail = try #require(driver.holder(holder.key), "\(name): \(holder.key)")
            #expect(detail.holder.key == holder.key, "\(name)")
            return detail.rows
        }
    }

    private func recordings() throws -> [Recording] {
        let folder = TestFolders.fixtures
        let files = try #require(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil))
        var result: [Recording] = []
        for case let file as URL in files where file.pathExtension == "json" {
            let data = try Data(contentsOf: file)
            let listSnapshots = ["permissions-installed-module-v1", "permissions-deny-revoke-v1", "permissions-save-unconfirmed-v1"]
            let isListSnapshot = listSnapshots.contains(file.deletingLastPathComponent().lastPathComponent)
            guard isListSnapshot || data.range(of: Data("permissions.list_all".utf8)) != nil else { continue }
            let object = try JSONSerialization.jsonObject(with: data)
            let path = String(file.path.dropFirst(folder.path.count + 1))
            scan(object, name: path, date: Date(timeIntervalSince1970: 1_060), into: &result)
        }
        return result.sorted { $0.name < $1.name }
    }

    private func scan(_ node: Any, name: String, date: Date, into result: inout [Recording]) {
        if let values = node as? [Any] {
            for (index, value) in values.enumerated() { scan(value, name: "\(name)[\(index)]", date: date, into: &result) }
            return
        }
        guard let object = node as? Object else { return }
        let time = (object["now_ms"] as? Double).map { Date(timeIntervalSince1970: $0 / 1_000) } ?? date
        let request = object["request"] as? Object
        if object["method"] as? String == "permissions.list_all" || request?["method"] as? String == "permissions.list_all" {
            let params = (request?["params"] as? Object) ?? request ?? (object["params"] as? Object)
            let reply = object["reply"] as? Object
            if let code = ((reply?["error"] ?? object["error"]) as? Object)?["code"] as? String {
                result.append(.init(name: name, body: [:], time: time, since: nil, refused: code))
            } else if let body = (reply?["result"] as? Object) ?? reply {
                result.append(.init(name: name, body: body, time: time, since: params?["since_version"] as? String, refused: nil))
            }
        }
        for (key, value) in object {
            let next = "\(name):\(key)"
            if key == "list_after" || key.hasPrefix("inventory_"), let body = value as? Object, body["modules"] is [Object] {
                // Some removal recordings keep the list without its request wrapper.
                result.append(.init(name: next, body: body, time: time, since: nil, refused: nil))
            } else {
                scan(value, name: next, date: time, into: &result)
            }
        }
    }
}
