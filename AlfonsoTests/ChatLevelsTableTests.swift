import CryptoKit
import Foundation
import Testing
@testable import Alfonso

struct ChatLevelsTableTests {
    private static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/chat-levels-v1")

    @Test func bundledTablesMatchPinnedManifestAndDecode() throws {
        let manifest = try Data(contentsOf: Self.fixtures.appendingPathComponent("SHA256SUMS"))
        #expect(digest(manifest) == "82258760a23fcf929cc98e90eb67da40b1877a6e3a05212675a84cb504610c0a")
        var digests: [String: String] = [:]
        for line in String(decoding: manifest, as: UTF8.self).split(whereSeparator: \.isNewline) {
            let parts = line.split(whereSeparator: \.isWhitespace)
            try #require(parts.count == 2)
            digests[String(parts[1])] = String(parts[0])
        }
        for resource in [ChatLevelsTable.Resource.levels, .toolKinds] {
            let expected = try #require(digests["\(resource.rawValue).json"])
            #expect(digest(try ChatLevelsTable.readBundledResource(resource)) == expected)
        }
        #expect(Bundle.main.url(forResource: "chat-levels", withExtension: "json") == nil)
        #expect(Bundle.main.url(forResource: "README", withExtension: "md") == nil)
        #expect(Bundle.main.url(forResource: "SHA256SUMS", withExtension: nil) == nil)
        _ = try loadTable()
    }

    @Test func decodedDefaultsAndLabelsMatchPinnedLevels() throws {
        let table = try loadTable()
        let expected = try fixtureObject("chat-levels.json")
        #expect(table.defaultLevel == expected["default_level"] as? String)

        let kinds = table.kinds.map { kind -> [String: Any] in
            ["id": kind.id, "label": kind.label,
             "short_form": kind.shortForm.map { $0 as Any } ?? NSNull(),
             "can_stand_apart": kind.canStandApart]
        }
        let levels = table.levels.map { level -> [String: Any] in
            ["id": level.id, "name": level.name, "sentence": level.sentence,
             "defaults": level.defaults.mapValues { ["show": $0.show, "group": $0.group, "short": $0.short] },
             "stretches": level.stretches, "bubbles": level.bubbles, "time": level.time,
             "tokens": level.tokens, "seal": level.seal, "lines": level.lines]
        }
        let stretches = table.stretches.map { ["id": $0.id, "label": $0.label] }
        let widths = table.widths.map { width -> [String: Any] in
            ["id": width.id, "label": width.label, "points": width.points, "default": width.default]
        }
        #expect(NSArray(array: kinds) == expected["kinds"] as? NSArray)
        #expect(NSArray(array: levels) == expected["levels"] as? NSArray)
        #expect(NSArray(array: stretches) == expected["stretches"] as? NSArray)
        #expect(NSArray(array: widths) == expected["widths"] as? NSArray)
    }

    @Test func toolSortUsesPinnedRulesInOrder() throws {
        let table = try loadTable().toolKinds
        let expected = try fixtureObject("tool-kinds.json")
        let expectedRules = try #require(expected["rules"] as? [[String: Any]])
        let rules = table.rules.map { rule -> [String: Any] in
            let condition = rule.when.map { ["field": $0.field, "any_of": $0.anyOf] as [String: Any] }
            return ["tool": rule.tool, "when": condition.map { $0 as Any } ?? NSNull(), "kind": rule.kind]
        }
        #expect(NSArray(array: rules) == NSArray(array: expectedRules))
        #expect(table.fallback == expected["fallback"] as? String)

        for rule in expectedRules {
            let tool = try #require(rule["tool"] as? String)
            let kind = try #require(rule["kind"] as? String)
            if let condition = rule["when"] as? [String: Any] {
                let field = try #require(condition["field"] as? String)
                let values = try #require(condition["any_of"] as? [String])
                for value in values {
                    #expect(table.kind(for: tool, input: [field: value]) == kind, "\(tool) \(field)=\(value)")
                }
                let unconditional = try #require(expectedRules.first {
                    $0["tool"] as? String == tool && $0["when"] is NSNull
                })
                #expect(table.kind(for: tool, input: [field: 42]) == unconditional["kind"] as? String)
                #expect(table.kind(for: tool, input: [field: "not-in-the-table"]) == unconditional["kind"] as? String)
            } else {
                #expect(table.kind(for: tool) == kind)
            }
        }
        #expect(table.kind(for: "not-a-pinned-tool") == "other")
    }

    @Test(arguments: [ChatLevelsTable.Resource.levels, .toolKinds])
    func damagedResourceReportsFailureWithoutReturningATable(_ damaged: ChatLevelsTable.Resource) throws {
        var failures: [Error] = []
        let table = ChatLevelsTable.load(readResource: { resource in
            resource == damaged ? Data("{broken".utf8) : try ChatLevelsTable.readBundledResource(resource)
        }, onFailure: { failures.append($0) })

        #expect(table == nil)
        #expect(failures.count == 1)
        let failure = try #require(failures.first)
        #expect(failure is DecodingError)
    }

    private func loadTable() throws -> ChatLevelsTable {
        try #require(ChatLevelsTable.load(onFailure: { Issue.record("Could not load bundled chat tables: \($0)") }))
    }

    private func fixtureObject(_ name: String) throws -> [String: Any] {
        let data = try Data(contentsOf: Self.fixtures.appendingPathComponent(name))
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
