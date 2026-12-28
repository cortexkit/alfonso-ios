import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct FlowCardStructureValidationTests {
    private let validRow: [String: Any] = ["label": "Runs", "change": "changed", "before": "Hourly", "after": "Daily"]

    private func comparison(_ row: [String: Any]) -> [String: Any] {
        ["against": "version 2", "note": "Author note", "rows": [row]]
    }

    private func expectIgnored(_ member: String, _ value: Any) throws {
        var object = try FlowCardStructureSamples.object("install")
        object.removeValue(forKey: "capabilities")
        let legacy = try ElicitationRecord(wire: object)
        object[member] = value
        #expect(try ElicitationRecord(wire: object) == legacy, "Malformed \(member) must not change the legacy card")
    }

    @Test func warningsAreStrictAndIndependent() throws {
        for value: Any in [NSNull(), "not an array", [], [""], ["a", 2], Array(repeating: "a", count: 5),
                           [String(repeating: "é", count: 151)], ["line\nbreak"], ["tab\there"]] {
            try expectIgnored("warnings", value)
        }
        var object = try FlowCardStructureSamples.object()
        object["capabilities"] = ["rows": [["label": "Invalid"]]]
        let record = try ElicitationRecord(wire: object)
        #expect(record.capabilities == nil)
        #expect(record.warnings == FlowCardStructureSamples.warnings)
        #expect(record.comparison == FlowCardStructureSamples.comparison)
        let warnings = Array(repeating: String(repeating: "é", count: 150), count: 4)
        object["warnings"] = warnings
        #expect(try ElicitationRecord(wire: object).warnings == warnings)
    }

    @Test func comparisonHasClosedObjectsAndRequiredMembers() throws {
        for value: Any in [NSNull(), [], "raw data", [:], ["rows": [validRow]],
                           ["against": "version 2"], ["against": "version 2", "rows": []],
                           ["against": "version 2", "rows": [validRow], "extra": true],
                           ["against": "version 2", "rows": Array(repeating: validRow, count: 25)],
                           ["against": "version 2", "rows": [validRow, 7]]] {
            try expectIgnored("comparison", value)
        }
        for key in ["label", "change", "before", "after"] {
            var row = validRow
            row[key] = NSNull()
            try expectIgnored("comparison", comparison(row))
        }
        for key in ["label", "change", "after"] {
            var row = validRow
            row.removeValue(forKey: key)
            try expectIgnored("comparison", comparison(row))
        }
        var row = validRow
        row["extra"] = "never shown"
        try expectIgnored("comparison", comparison(row))
        for key in ["against", "note", "rows"] {
            var value = comparison(validRow)
            value[key] = NSNull()
            try expectIgnored("comparison", value)
        }
    }

    @Test func everyChangeShapeIsCheckedAndFutureTokensStayReadable() throws {
        for row: [String: Any] in [
            ["label": "L", "change": "added", "before": "old", "after": "new"],
            ["label": "L", "change": "added", "before": "old"],
            ["label": "L", "change": "removed", "before": "old", "after": "new"],
            ["label": "L", "change": "removed", "after": "new"],
            ["label": "L", "change": "future"],
            ["label": "L", "change": "Changed", "after": "new"],
            ["label": "L", "change": "future-kind", "after": "new"],
            ["label": "L", "change": "future1", "after": "new"],
            ["label": "L", "change": "é", "after": "new"]
        ] { try expectIgnored("comparison", comparison(row)) }
        for values: [String: String] in [["before": "Old"], ["after": "New"], ["before": "Old", "after": "New"]] {
            var row: [String: Any] = ["label": "Future", "change": "future_kind"]
            values.forEach { row[$0.key] = $0.value }
            let decoded = try #require(ElicitationStructuredContent.comparison(comparison(row))?.rows.first)
            #expect(decoded.change == "future_kind")
            #expect(decoded.before == values["before"])
            #expect(decoded.after == values["after"])
        }
    }

    @Test func capabilitiesRejectPartialRowsNullsAndUnknownKeys() throws {
        let row: [String: Any] = ["label": "Can read", "value": "Findings"]
        for value: Any in [NSNull(), [], "raw data", [:], ["rows": []],
                           ["rows": [row], "extra": true], ["rows": [row, NSNull()]],
                           ["rows": Array(repeating: row, count: 25)]] {
            try expectIgnored("capabilities", value)
        }
        for key in ["label", "value"] {
            var invalid = row
            invalid.removeValue(forKey: key)
            try expectIgnored("capabilities", ["rows": [row, invalid]])
            invalid[key] = NSNull()
            try expectIgnored("capabilities", ["rows": [invalid]])
        }
        try expectIgnored("capabilities", ["rows": [["label": "L", "value": "V", "extra": 1]]])
    }

    @Test func byteBoundsWhitespaceAndNewlinesArePreserved() throws {
        var row = validRow
        row["label"] = String(repeating: "é", count: 32)
        row["change"] = String(repeating: "a", count: 32)
        let long = "\n café\n" + String(repeating: "x", count: 1_200 - "\n café\n".utf8.count)
        row["before"] = long
        row["after"] = long
        let value: [String: Any] = ["against": String(repeating: "é", count: 60), "note": long,
                                    "rows": Array(repeating: row, count: 24)]
        let decoded = try #require(ElicitationStructuredContent.comparison(value))
        #expect(decoded.rows.count == 24)
        #expect(decoded.note == long)
        #expect(decoded.rows.allSatisfy { $0.before == long && $0.after == long })
        for (key, limit) in [("label", 64), ("change", 32), ("before", 1_200), ("after", 1_200)] {
            for text in ["", String(repeating: "a", count: limit + 1)] {
                var invalid = row
                invalid[key] = text
                try expectIgnored("comparison", comparison(invalid))
            }
        }
        for (key, limit) in [("against", 120), ("note", 1_200)] {
            for text in ["", String(repeating: "é", count: limit / 2 + 1)] {
                var invalid = value
                invalid[key] = text
                try expectIgnored("comparison", invalid)
            }
        }
        let capabilities = ElicitationStructuredContent.capabilities([
            "rows": Array(repeating: ["label": String(repeating: "é", count: 32), "value": long], count: 24)])
        #expect(capabilities?.rows.count == 24)
        #expect(capabilities?.rows.first?.value == long)
        for (key, limit) in [("label", 64), ("value", 1_200)] {
            for text in ["", String(repeating: "é", count: limit / 2 + 1)] {
                var invalid = ["label": "L", "value": "V"]
                invalid[key] = text
                try expectIgnored("capabilities", ["rows": [invalid]])
            }
        }
        #expect(ElicitationStructuredContent.warnings([" "]) == [" "])
    }

    @Test func allC0AndC1ControlsAreRejectedExceptLongTextNewlines() throws {
        for scalar in Array(0...31) + Array(127...159) {
            let text = "a" + String(try #require(UnicodeScalar(scalar))) + "b"
            try expectIgnored("warnings", [text])
            var against = comparison(validRow)
            against["against"] = text
            try expectIgnored("comparison", against)
            var label = validRow
            label["label"] = text
            try expectIgnored("comparison", comparison(label))
            try expectIgnored("capabilities", ["rows": [["label": text, "value": "V"]]])
            if scalar == 10 { continue }
            for key in ["before", "after"] {
                var row = validRow
                row[key] = text
                try expectIgnored("comparison", comparison(row))
            }
            var note = comparison(validRow)
            note["note"] = text
            try expectIgnored("comparison", note)
            try expectIgnored("capabilities", ["rows": [["label": "L", "value": text]]])
        }
    }
}
